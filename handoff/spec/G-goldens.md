# Section G: goldens of binding, planning and reporting, and the front end's baseline timings

## 0. Header

| | |
|---|---|
| Section | G (goldens) |
| Worktree | `../ESPice-fe-goldens` |
| Branch | `dev/fe-goldens` |
| Base | `dev/netlist-language` at `b788538de3321cead4b094cf750bcddbaf61d3d2` |
| Spec author (message this name with any question) | `spec-goldens` |
| Files owned | `tools/flat_name.zig`, `tools/prepdump_text.zig`, `tools/prepdump_value.zig`, `tools/prepdump_rows.zig`, `tools/prepdump.zig`, `tools/golden.sh`, `tools/gen_ladder_esp.py`, `tools/gen_pdk_esp.py` (all new); one insertion each in `build.zig`, `TESTING.md`, `CHANGELOGS.md`. This section owns that `build.zig` insertion: it is the one exception to "never edit build.zig" |
| Never touch | every other file; `tools/nldump.zig` and `tools/reader_refactor.py` in particular |

PART 1 is for the implementer (steps 1 to 6, one commit each, no `zig`, no `nix`). PART 2 is for the build lane (`verify-runner`), after PART 1 is committed; the implementer does not run it.

Paths used below (set them in every command line; a shell keeps nothing between commands):

```
Q=handoff/bin/q
G=handoff/spec/G-ref
```

### 0.1 Baseline numbers already measured (spec author, 2026-11-15)

Deck `tests/conformance/tests/netlist/stress/scaling_rc_ladder_100k.sp` (4,244,694 bytes, 200,003 cards), command `espice --plan --timing-in-depth DECK`, the two laps `frontend (source, parsing, HDL)` (prepare) and `Problem creation (expansion, binding, topology)` (build):

| Run | prepare ms, median (fastest-slowest) | build ms, median (fastest-slowest) | 1-minute load average |
|---|---|---|---|
| 21 runs, `taskset -c 0-15` (the 16 P-core threads) | 52.8 (48.2-427.0) | 40.3 (39.2-122.6) | 60.3 |
| 21 runs, the same | 67.3 (60.3-97.8) | 50.2 (47.6-80.5) | 15.7 |
| 21 runs, the same | 114.7 (70.0-165.2) | 89.4 (56.3-142.7) | 14.2 |
| 21 runs, `taskset -c 2` (one busy core) | 328.9 (225.3-876.2) | 200.9 (130.3-713.7) | not recorded |

- Binary: `../ESPice/zig-out/bin/espice`, 144 MB, stripped, installed 2026-11-10 from the owner's checkout (branch `dev/performance`, an older commit than this section's base). Its build flags were not recorded; `build.zig` defaults to ReleaseFast and strips every non-Debug build, so it is a release build, mode unconfirmed.
- Machine: Intel i9-14900HX, 32 threads, shared with other agents' builds the whole time; the load figure is `uptime` when each run started.
- So the fastest observed laps are **48 ms and 39 ms**, and the best median **53 ms and 40 ms**. The earlier figures of 225 ms and 133 ms are the fastest laps of the run pinned to one busy core: a scheduling artefact, not the front end's speed. PART 2 step L7 measures the numbers again on a binary built from this branch with recorded flags.
- Reader alone, Debug build, the same deck and its line-for-line twin in the ESPice language (step 5's generator): `nldump --reps 3` parses the legacy text in 776 ms and the language text (today's two-pass path) in 2,512 ms, and their parsed `Netlist` dumps are byte-identical (hash `073b5c65b5e3a7fcb28c4e11f09c8875`, 34,346,144 bytes).

### 0.2 What this section builds

- `tools/prepdump.zig`, a sibling of `tools/nldump.zig` (nldump links `core` and `netlist` only and rebuilds in seconds; these dumps need the whole front end and all 87 device objects). It runs the front end as `Problem.init` does (`frontend.prepare`, `loadModels`, `build`; src/espice/Problem.zig:414-417) and prints, per deck, one row: path, status, exemption markers, and the SHA-256 of the **full** and of the **semantic** text of four dumps: `bound`, `plan`, `report`, `rows`. §A fixes every format.
- `tools/flat_name.zig`: the ONE name map (`m.x1.m1` -> `x1.m1`, `i(v.x1.vs)` -> `i(x1.vs)`), used by the semantic text and, later, wherever a recorded expectation names a vector.
- `tools/prepdump_text.zig`: the exemption markers of a legacy deck's text (`vec`, `pat`, `poly`, `rcl`).
- `tools/golden.sh`: runs prepdump one process per deck (a crash is a row), `diff` for one reader before and after a change, `pairs` for two input texts of one circuit.
- `tools/gen_ladder_esp.py`, `tools/gen_pdk_esp.py`: the two decks in the ESPice language that PART 2 times through today's two-pass path, the baseline a one-pass reader must beat.
- No read-only accessor is added anywhere: everything is reached through public fields and existing hooks.

### 0.3 Reference files (read-only, under `$G`)

You copy files from here; you never edit them. sha256 of each:

| File under `$G` | sha256 |
|---|---|
| `part1/modify.patch` | `06a90810fde42cf975d9adb3d9a5c024498791c67914dd508f0832fb4f9aded9` |
| `part1/red/flat_name.zig` | `6981fb62ed579353456a203383ad6c69b00e10ed203d3a6b5419c3cd5ef6d6b3` |
| `part1/red/prepdump_text.zig` | `8431b1075d754d29e2cfa89372cce19c41148618af1a669d34b6654785bb91ec` |
| `part1/red/prepdump_value.zig` | `8554fab5df8e4df3970666802dcc31e4c771c4eea2eeaafe9fd317f491aff0ce` |
| `part1/tools/flat_name.zig` | `5fb16d230f9035c434840da0a9ec056eea44f36db012ed0d1654e2fde7770bfe` |
| `part1/tools/gen_ladder_esp.py` | `8538b1fc5a5a1587793d8ba4091aee422c642facb493c59df45d7f2603118d65` |
| `part1/tools/gen_pdk_esp.py` | `f6ca91fc26900f91cda69ca14938d13a59019fe5b62cb11439d13457454107e9` |
| `part1/tools/golden.sh` | `b3f45f6876122f47f1f8cf43ae2a481ace0a30778bf5a532acf825cbaf68c4c9` |
| `part1/tools/prepdump.zig` | `c502ac7362dc18b9fa85e1eb015764c18762d5433193c932954e15398579ef8a` |
| `part1/tools/prepdump_rows.zig` | `27e3bdee1f03c233fa7171e6df776c019e86b94812268f408987d9e938f0aed8` |
| `part1/tools/prepdump_text.zig` | `8f976ab87b2f4050d9f4165882734f2c94d8a0bc712dacb75d5aced09d09ecf0` |
| `part1/tools/prepdump_value.zig` | `9afb9289c5dacf8a0959d065457f857aa4c7fa66eef11056aa93a634236cf9bd` |
| `part2/L1-check.sh` | `d0d73109348c262c7738525adf0fc336db5f0b5ab0493132f7810c814d350529` |
| `part2/L2-build.sh` | `e005a2af94c6a21e964292bb9271040772ecbb3236e4265b42d0de1b8a585bc3` |
| `part2/L3-example.sh` | `5aca0a02f7eb0892e318bb30831757aea06568f4720156c2b5426040a25ea100` |
| `part2/L4-goldens.sh` | `d6ff1dc33b766a529896710831c492f82483d1049582ac4f9dc6b783f842935b` |
| `part2/L5-determinism.sh` | `e3bb34831d8caee7d72cd91c0ed474ddca4865bf53ac032bff2a1c39d5e532e7` |
| `part2/L6-netlist.sh` | `885f3200f45b5d92c2c95227df0b22a96d3aaaed5bffed58ded8a3d908d9fc50` |
| `part2/L7-timings.sh` | `46590b2a27651a38114bd06c6c6a33749aac8608af99cb573600edc79ec9a762` |
| `part2/L8-profile.sh` | `17502b18f063f5425c1d3be06ac8fa5d1db7a4769f6e47a27b492fe91d4fe6c2` |
| `part2/L9-report.sh` | `d6ba256e945ba001bfbcc437d76becb2963be8ee49201ac9433d6bb1c24d523b` |
| `part2/check_format.sh` | `b1305e5f6bab0a71a170c337d472b300101b384a71749b2165211d81f7aa135d` |
| `part2/env.sh` | `35716337be62c8c29222d3d4f8ae8fe2ce52600e2c162ffd0907f918d803a0e8` |
| `part2/profile_run.sh` | `9a47ec29ba1576a377c0f3e78540fbc50c68dc1e76d3ba7bfeb36ed616edd7df` |
| `part2/profile_stages.py` | `cf1e567c6930607eb0634279c2ecb70982a62dd676e0150accc2d738beaad53d` |
| `part2/stub_check.sh` | `6aa101c610a4bd3df3d886882e21bb58a4a11df8d329ec044c9e74c35c598fcb` |
| `part2/expect/corpus-exempt.tsv` | `5cf884cc6763c160854118976067b7d763b15f03fa3b8604a70f7aed3270fefd` |
| `part2/expect/corpus-rows.tsv` | `74396878be20f64a0ae0e3364377d0199ddcfbc01a0c708cde4cd087b1d76dfb` |
| `part2/expect/fields.txt` | `7af8ccecc9daabd575496b324ba9baddc517683e91f841576437e1af3ed1d260` |
| `part2/expect/rows.tsv` | `6380c5929ae4ae52a15e0e4acda55df210c2a6d0e7f3663c4065cafd194835b7` |
| `part2/stub/frontend.zig` | `5477a92f8ab2f7e2c7ee418d232337f7062c49eca95324b595884f21ee63069c` |
| `part2/stub/decks/docs/examples/alter.sp` | `fe8edeeb98cc6d3b93cf2d57000254b84bd9eba34b4df7ce4b87db8b937b7703` |
| `part2/stub/decks/docs/examples/divider.sp` | `d48b9553491ffcfc6272358151abed78e5a972e501e922515cf04cf1b8644487` |
| `part2/stub/decks/docs/examples/fail.sp` | `fe8edeeb98cc6d3b93cf2d57000254b84bd9eba34b4df7ce4b87db8b937b7703` |
| `part2/stub/decks/docs/examples/hier.sp` | `ba45d8783991ad400a73396eb13ce97d6b1134e065d0125c31bc31b41a5af13a` |
| `part2/stub/decks/docs/examples/marks.sp` | `38a1e7f5443b91f36696bf177f3540421acaa2b647f12162b4d35ee1ebb19302` |

(`part2/expect/` also holds 32 expected text dumps that `part2/stub_check.sh` compares; `part2/stub/` and `part2/expect/` were produced by the spec author with the staged tool sources, the real `core` and `netlist` modules of the base commit, and the stand-in front end `part2/stub/frontend.zig`.)

What the spec author verified, and how: the three leaf files' tests with `$Q test file` in this worktree (red and green lines below are copied from those runs); `build.zig` after step 6 with `$Q fmt` and `$Q check core` (it configures); `tools/golden.sh` and both generators with their self-tests; the row dump, the markers and both generators' output through the real reader of the base commit (in a scratch build); every lane script with `bash -n` and shellcheck, and L7, L8, L9 dry-run on an older binary. **Not verified:** `tools/prepdump.zig` compiled against the real `frontend` module and linked (PART 2, L1 and L2 do it first).

# PART 1: implementer

Rules that are special to this section (they add to `RULES.md`, they do not replace it):

- The code of every new file is staged. "Write the code" means `cp` the staged file. Do not retype, reformat or improve it.
- A Zig step is red first: you copy the staged RED variant (the same file with one function not written yet), see the stated failure, then copy the final file.
- `$Q test file` needs the file's directory to hold everything it imports: `tools/prepdump_value.zig` imports `flat_name.zig` beside it, so the steps go in this order.
- Stop rule, restated: output that differs from what a step says, in any line it quotes -> stop and message `spec-goldens` with the command and its full output. Never edit a staged file or a test.

First actions (after `RULES.md` "Always" 1): `git -C ../ESPice-fe-goldens status --short` prints nothing; `git -C ... rev-parse --abbrev-ref HEAD` prints `dev/fe-goldens`; `git -C ... rev-parse HEAD` prints `b788538de3321cead4b094cf750bcddbaf61d3d2`.

### Step 1: `tools/flat_name.zig`

a. **Files.** Create `tools/flat_name.zig` (144 lines with its tests; under 500). It imports std only.

b. **Public items, verbatim.** The bodies are in the staged file; do not retype them.

```zig
/// What the text is: one device (card) name, one node name, or a vector or
/// label that may name several (`i(v.x1.vs)`, `@m.x1.m1[gm]`, `r.x1.r1@r`).
pub const Kind = enum { device, node, vector };

/// Writes `legacy` into `out` with every legacy device name in its path
/// form and returns the written part; `out` may be `legacy`'s own bytes.
/// Bytes are otherwise unchanged (case included). The rule, per name:
/// - `.device`: a name whose first segment is one ASCII letter and which has
///   three or more dot-separated segments loses that letter and its dot
///   (`r.x1.r1` is `x1.r1`); any other name is a top-level card's.
/// - `.node`: unchanged, unless it holds a `#`: a device's own node is
///   named after the device (`v.x1.vp#res`), and the part before the `#`
///   follows the device rule.
/// - `.vector`: split at every byte that is not a letter, a digit or one of
///   `_ . $ #`. A piece inside `v(...)` follows the node rule; any other
///   piece the device rule, after a leading `onoise_` or `inoise_`.
/// A top-level card or a node whose own name starts `<letter>.` and has
/// three segments is indistinguishable from a flattened device and is
/// mapped too. Asserts that `out` holds `legacy.len` bytes.
pub fn flatName(out: []u8, legacy: []const u8, kind: Kind) []const u8;
```

c. **Tests, verbatim** (they are the last part of the same file; each names its oracle in its first comment):

```zig
test "flatName: the names of a hierarchical deck" {
    // Oracle: the names today's reader gives docs/examples/opamp_subckt.sp
    // (`X1 0 inv out opamp`, whose body holds E1, R1, C1, E2, Ro and the
    // nets int, p1, drv), read off `nldump --text`, against the instance
    // path the language defines for each.
    const t = std.testing;
    var buf: [64]u8 = undefined;
    for ([_][2][]const u8{
        .{ "e.x1.e1", "x1.e1" }, .{ "r.x1.r1", "x1.r1" }, .{ "c.x1.c1", "x1.c1" }, .{ "e.x1.e2", "x1.e2" },           .{ "r.x1.ro", "x1.ro" },
        // Top-level cards and a free-named device two levels down.
        .{ "vin", "vin" },       .{ "r1", "r1" },         .{ "rl", "rl" },         .{ "r.x1.xc.load", "x1.xc.load" }, .{ "M.X1.M1", "X1.M1" },
        // Two segments are a top-level name with a dot, not a flattened one.
        .{ "r.a", "r.a" },       .{ "x1.r1", "x1.r1" },
    }) |row| try t.expectEqualStrings(row[1], flatName(&buf, row[0], .device));
    for ([_][2][]const u8{
        .{ "x1.int", "x1.int" }, .{ "x1.p1", "x1.p1" },           .{ "0", "0" },             .{ "inv", "inv" },
        // A node of a doubly nested instance named by one letter keeps its name.
        .{ "a.b.n1", "a.b.n1" },
        // A device's own node carries the device's name.
        .{ "v.x1.vp#res", "x1.vp#res" }, .{ "vp1#res", "vp1#res" },
    }) |row| try t.expectEqualStrings(row[1], flatName(&buf, row[0], .node));
    for ([_][2][]const u8{
        .{ "i(v.x1.vs)", "i(x1.vs)" },                                           .{ "v(x1.int)", "v(x1.int)" },
        .{ "v(x1.int,x1.p1)", "v(x1.int,x1.p1)" },                               .{ "v(a.b.n1)", "v(a.b.n1)" },
        .{ "v(v.x1.vp#res)", "v(x1.vp#res)" },                                   .{ "@m.xp.msky130_fd_pr__pfet_01v8[gm]", "@xp.msky130_fd_pr__pfet_01v8[gm]" },
        .{ "@m1[gm]", "@m1[gm]" },                                               .{ "onoise_r.x1.r1", "onoise_x1.r1" },
        .{ "r.x1.r1@r", "x1.r1@r" },                                             .{ "nch@vth0", "nch@vth0" },
        .{ "v(out)*i(v.x1.vs) + V(e.x1.e1#p)", "v(out)*i(x1.vs) + V(x1.e1#p)" }, .{ "time", "time" },
        .{ "p=1.5, r.x1.r1=2", "p=1.5, x1.r1=2" },                               .{ "", "" },
    }) |row| try t.expectEqualStrings(row[1], flatName(&buf, row[0], .vector));
}

test "flatName: in place, and never longer" {
    var text = "i(v.x1.vs) @m.x1.m1[id]".*;
    try std.testing.expectEqualStrings("i(x1.vs) @x1.m1[id]", flatName(&text, &text, .vector));
    // Seeded bytes: the output is the input less whole `<letter>.` pairs.
    var prng = std.Random.DefaultPrng.init(1);
    const rand = prng.random();
    for (0..2000) |_| {
        var in: [24]u8 = undefined;
        for (&in) |*c| c.* = "abx1.#(),@_ v"[rand.uintLessThan(usize, 13)];
        var out: [24]u8 = undefined;
        inline for (.{ Kind.device, Kind.node, Kind.vector }) |kind| {
            const got = flatName(&out, &in, kind);
            try std.testing.expect(got.len <= in.len and (in.len - got.len) % 2 == 0);
            // A second pass may strip again only where the first exposed a new `<letter>.` head.
            if (kind == .node and std.mem.findScalar(u8, &in, '#') == null) try std.testing.expectEqualStrings(&in, got);
        }
    }
}
```

d. **Commands**, from the top of the worktree, one at a time:

1. Red. `cp "$G/part1/red/flat_name.zig" tools/flat_name.zig`, then `$Q test file tools/flat_name.zig`. It must fail, and its output must contain exactly these lines (among others), ending `Q_EXIT=1`:
   ```
   expected:
   x1.e1
   found:
   e.x1.e1
   ```
2. Green. `cp "$G/part1/tools/flat_name.zig" tools/flat_name.zig`, then `sha256sum tools/flat_name.zig` must print `5fb16d230f9035c434840da0a9ec056eea44f36db012ed0d1654e2fde7770bfe`, then `$Q test file tools/flat_name.zig` must end with:
   ```
   All 2 tests passed.
   Q_EXIT=0
   ```
3. `$Q fmt tools/flat_name.zig` must print `Q_EXIT=0` and name no file. (If it names the file, stop and message `spec-goldens`: do not run `$Q fix` on a staged file.)

e. **Commit.** `git add tools/flat_name.zig` and commit with the subject `tools: flat_name maps a legacy flattened name to its path form`.

### Step 2: `tools/prepdump_text.zig`

a. **Files.** Create `tools/prepdump_text.zig` (168 lines with its tests; under 500). It imports std only.

b. **Public items, verbatim.** The bodies are in the staged file; do not retype them.

```zig
/// The constructs a legacy deck may use that the language does not keep,
/// each rewritten by the translator into another structure (`pwl`,
/// `bsource`), so such a deck's dumps need not equal its translation's.
pub const Markers = struct {
    /// A `.vec` card in the deck file itself.
    vec: bool = false,
    /// A V or I card with a `PAT(` source.
    pat: bool = false,
    /// A card with a `POLY(` form.
    poly: bool = false,
    /// An R, C or L card whose value reads `v(`, `i(`, `time`, `temper`
    /// or `hertz`, or a C card with `q=`.
    rcl: bool = false,
    /// Writes the set markers by name, comma-separated in the order above;
    /// `-` when none is set.
    pub fn write(m: Markers, w: *Io.Writer) Io.Writer.Error!void;
};

/// Sets in `marks` the markers the deck `text` shows, one physical line at
/// a time; its first line is the title and no card, and a `+` line belongs
/// to the card above it. Text only: a card of a subcircuit no instance
/// reaches counts.
pub fn scan(text: []const u8, marks: *Markers) void;

/// Whether `t` is spelled as a number: a mantissa, an exponent, then
/// letters only (a scale and a unit). `2n3904` is a name.
pub fn isNumberText(t: []const u8) bool;
```

c. **Tests, verbatim** (they are the last part of the same file; each names its oracle in its first comment):

```zig
test scan {
    // Oracle: each card by hand against the four constructs' definitions.
    const t = std.testing;
    const cases = [_]struct { []const u8, Markers }{
        .{ "t\nR1 a b 1k\nC1 b 0 1p\nV1 a 0 PULSE(0 1 0 1n 1n 5n 10n)\n", .{} },
        .{ "t\n.vec 'stim.vec'\n", .{ .vec = true } },
        .{ "Capacitor island: charge before time stepping, v(a)\n.vector x\nRtime a 0 1k\n", .{} },
        .{ "t\nV1 a 0 PAT (1 0 0 1n 1n 5n b0101)\n", .{ .pat = true } },
        .{ "t\nR1 a pat 1k\nE1 o 0 POLY(2) a 0 b 0 0 1 1\n", .{ .poly = true } },
        .{ "t\nG1 o 0\n+ poly (1) a 0 0 1\n", .{ .poly = true } },
        .{ "t\nR1 a b r='v(a)*2'\n", .{ .rcl = true } },
        .{ "t\nR1 a b\n+ {1k*(1+TEMPER/100)}\n", .{ .rcl = true } },
        .{ "t\nC1 a b q='1p*v(a,b)'\nL1 a b 1n\n", .{ .rcl = true } },
        .{ "t\nC1 a b Q = 1p\n", .{ .rcl = true } },
        .{ "t\nR1 v(a) b 1k\nB1 o 0 v=v(a)*time\nRx a b 'rtime*hertz_x'\n", .{} },
    };
    for (cases) |case| {
        var got: Markers = .{};
        scan(case[0], &got);
        try t.expectEqual(case[1], got);
    }
}

test "a number is told from a name that starts with one" {
    const t = std.testing;
    for ([_][]const u8{ "1k", "1", "0.5", ".5", "-1.5e-3", "1e3", "10pF", "1meg", "2.2kOhm", "+3" }) |s| try t.expect(isNumberText(s));
    for ([_][]const u8{ "2n3904", "r1", "", ".", "1.2.3x4", "a", "-", "1k2", "n1" }) |s| try t.expect(!isNumberText(s));
}
```

d. **Commands**, from the top of the worktree, one at a time:

1. Red. `cp "$G/part1/red/prepdump_text.zig" tools/prepdump_text.zig`, then `$Q test file tools/prepdump_text.zig`. It must fail, and its output must contain exactly these lines (among others), ending `Q_EXIT=1`:
   ```
   1/2 prepdump_text.decltest.scan...expected true, found false
   1 passed; 0 skipped; 1 failed.
   ```
2. Green. `cp "$G/part1/tools/prepdump_text.zig" tools/prepdump_text.zig`, then `sha256sum tools/prepdump_text.zig` must print `8f976ab87b2f4050d9f4165882734f2c94d8a0bc712dacb75d5aced09d09ecf0`, then `$Q test file tools/prepdump_text.zig` must end with:
   ```
   All 2 tests passed.
   Q_EXIT=0
   ```
3. `$Q fmt tools/prepdump_text.zig` must print `Q_EXIT=0` and name no file. (If it names the file, stop and message `spec-goldens`: do not run `$Q fix` on a staged file.)

e. **Commit.** `git add tools/prepdump_text.zig` and commit with the subject `tools: prepdump_text marks the constructs that leave the language`.

### Step 3: `tools/prepdump_value.zig`

a. **Files.** Create `tools/prepdump_value.zig` (369 lines with its tests; under 500). It imports std, `core` and `flat_name.zig` beside it; its test run also runs the two tests of `flat_name.zig`, which is why 5 pass. `field_classes` is the complete list of the fields whose strings are names or source text; §A.4 explains each class.

b. **Public items, verbatim.** The bodies are in the staged file; do not retype them.

```zig
/// What a field's strings are, which decides how the semantic text holds
/// them: a `value` as it is; a `device` (card) name, a `node` name or a
/// `vector` naming them through `flat_name.flatName` and in lower case;
/// `text` (source text as written, or a label echoing it) not at all.
pub const Class = enum { value, device, node, vector, text };

/// Every field whose class is not `value`: the type, the field (for a
/// union, the tag), the class. A field not listed is a `value`.
pub const field_classes = .{
    .{ core.Deck, "title", Class.text },
    .{ core.Deck, "probe_labels", Class.vector },
    .{ core.Deck, "opvar_labels", Class.vector },
    .{ core.Stim, "nodes", Class.node },
    .{ core.Topology, "dc_loop", Class.device },
    .{ core.Topology, "cutset", Class.node },
    .{ core.Topology, "no_dc_path", Class.node },
    .{ core.Variants, "labels", Class.vector },
    .{ core.Mosra, "names", Class.device },
    .{ core.SoaLimit, "name", Class.device },
    .{ core.SoaLimit, "pos", Class.vector },
    .{ core.SoaLimit, "neg", Class.vector },
    .{ core.QueryBindings, "v_names", Class.device },
    .{ core.QueryBindings, "i_names", Class.device },
    .{ core.OpVar, "label", Class.vector },
    .{ core.NoiseGap, "card", Class.device },
    .{ core.MeasureClause, "vec", Class.vector },
    .{ core.MeasureClause, "vec2", Class.vector },
    .{ core.MeasureOp, "vector", Class.vector },
    .{ core.query.CardRef, "name", Class.device },
    .{ core.query.CardNames, "names", Class.device },
    .{ core.query.Four, "label", Class.text },
    .{ core.query.Fft, "label", Class.text },
    .{ core.query.XfSource, "name", Class.device },
    .{ core.query.Sens.AcSource, "name", Class.device },
    .{ core.query.Variations, "labels", Class.vector },
};

/// One dump's two texts. Either may be absent.
pub const Pair = struct {
    /// Everything.
    full: ?*Io.Writer,
    /// What does not depend on the input's spelling.
    sem: ?*Io.Writer,
    /// Writes `bytes` to both texts.
    pub fn all(p: Pair, bytes: []const u8) Io.Writer.Error!void;
    /// Prints to both texts.
    pub fn print(p: Pair, comptime fmt: []const u8, args: anytype) Io.Writer.Error!void;
    /// The pair that writes the full text alone.
    pub fn fullOnly(p: Pair) Pair;
};

/// What every dumped value is read against.
pub const Ctx = struct {
    /// The work directory and a `/`, which no dump holds (`writeText`).
    cwd: []const u8,
    /// The deck's library: its type names by id. Borrowed.
    types: []const []const u8,
    /// Holds a mapped name longer than the stack buffer until the deck is done.
    scratch: Allocator,
    /// The library's name of `t`. Asserts that `t` is `.unset` or registered.
    pub fn typeName(ctx: Ctx, t: core.DeviceType) []const u8;
};

/// What a dump fails with, spelled out because the dumps recurse: the
/// writer's errors, a long name's allocation, a batch's `param_layout`'s
/// and `Temper.eval`'s.
pub const DumpError = Io.Writer.Error || error{ OutOfMemory, TooManyInstances };

/// How `writeText` writes bytes: as they are, or hex-escaped.
pub const Bytes = enum { raw, escaped };

/// The class of field (or union tag) `field` of `T`.
pub fn classOf(comptime T: type, comptime field: []const u8) Class;

/// Writes `v` as canonical text: every number exact (a float by its bits),
/// a string by its bytes and `class` (`writeName`), an enum by its tag
/// name, a device type by its library name, a slice in order with its
/// length, and never an address: a pointer to a function prints `fn`, one
/// to `anyopaque` prints `opaque`, any other the value it points at. A
/// struct field or union tag takes its own class (`classOf`); a `text`
/// one goes to the full text alone, name and all.
pub fn dumpValue(p: Pair, ctx: Ctx, comptime T: type, v: T, comptime class: Class) DumpError!void;

/// Writes the string `s` in quotes: to the full text as it is, to the
/// semantic text as its class says: a `device`, `node` or `vector` through
/// `flat_name.flatName` and in ASCII lower case, a `value` as it is.
/// Asserts that a `text` string has no semantic text to go to.
pub fn writeName(p: Pair, ctx: Ctx, class: Class, s: []const u8) DumpError!void;

/// Writes `s` without the work directory wherever it appears: an include
/// found from the work directory is named absolutely
/// (source_search.locate), and a dump is the same bytes from any checkout.
pub fn writeText(w: *Io.Writer, cwd: []const u8, s: []const u8, how: Bytes) Io.Writer.Error!void;

/// A bool as every dump prints it.
pub fn tf(b: bool) u8;
```

c. **Tests, verbatim** (they are the last part of the same file; each names its oracle in its first comment):

```zig
test "dumpValue: plain values are the same text twice" {
    // Oracle: each text written by hand from the rules of `dumpValue`.
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const ctx: Ctx = .{ .cwd = "/w/", .types = &.{ "capacitor", "resistor" }, .scratch = arena.allocator() };
    const Plain = struct { on: bool, n: u32, x: f64, list: []const f64, pair: [2]u16, none: ?u8, kind: core.query.Method, t: core.DeviceType, u: core.DeviceType };
    var full_buf: [512]u8 = undefined;
    var sem_buf: [512]u8 = undefined;
    var full: Io.Writer = .fixed(&full_buf);
    var sem: Io.Writer = .fixed(&sem_buf);
    try dumpValue(.{ .full = &full, .sem = &sem }, ctx, Plain, .{
        .on = true,
        .n = 7,
        .x = -0.0,
        .list = &.{ 0, 1, 1000 },
        .pair = .{ 3, 4 },
        .none = null,
        .kind = .gear_2,
        .t = @fromBackingInt(1),
        .u = .unset,
    }, .value);
    const want = "{on=t;n=7;x=8000000000000000;list=[3:0,3ff0000000000000,408f400000000000,];pair=[3,4,];none=null;kind=gear_2;t=resistor;u=unset;}";
    try t.expectEqualStrings(want, full.buffered());
    try t.expectEqualStrings(want, sem.buffered());
}

test "dumpValue: the semantic text maps names, drops source text and prints no address" {
    // Oracle: by hand. A card name loses its legacy letter and its case
    // (flat_name.zig); a `.four` plot label is source text; a function
    // pointer and an untyped context print their kind.
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const ctx: Ctx = .{ .cwd = "/w/", .types = &.{ "capacitor", "resistor" }, .scratch = arena.allocator() };
    var full_buf: [2048]u8 = undefined;
    var sem_buf: [2048]u8 = undefined;
    var full: Io.Writer = .fixed(&full_buf);
    var sem: Io.Writer = .fixed(&sem_buf);
    const p: Pair = .{ .full = &full, .sem = &sem };

    try dumpValue(p, ctx, core.query.CardRef, .{ .type = @fromBackingInt(1), .index = 3, .name = "R.X1.R1" }, .value);
    try t.expectEqualStrings("{type=resistor;index=3;name=\"R.X1.R1\";}", full.buffered());
    try t.expectEqualStrings("{type=resistor;index=3;name=\"x1.r1\";}", sem.buffered());

    full.end = 0;
    sem.end = 0;
    try dumpValue(p, ctx, core.Topology, .{ .dc_loop = "L.X1.L1", .cutset = "a.b.c" }, .value);
    try t.expectEqualStrings("{dc_loop=\"L.X1.L1\";cutset=\"a.b.c\";no_dc_path=null;}", full.buffered());
    try t.expectEqualStrings("{dc_loop=\"x1.l1\";cutset=\"a.b.c\";no_dc_path=null;}", sem.buffered());

    full.end = 0;
    sem.end = 0;
    try dumpValue(p, ctx, []const core.MeasureOp, &.{ .{ .vector = "i(V.X1.Vs)" }, .neg, .{ .num = 1 } }, .value);
    try t.expectEqualStrings("[3:vector(\"i(V.X1.Vs)\"),neg(),num(3ff0000000000000),]", full.buffered());
    try t.expectEqualStrings("[3:vector(\"i(x1.vs)\"),neg(),num(3ff0000000000000),]", sem.buffered());

    // The work directory leaves both texts; a plain string keeps its case.
    full.end = 0;
    sem.end = 0;
    try dumpValue(p, ctx, core.NoiseGap, .{ .card = "R1", .key = "/w/Kf" }, .value);
    try t.expectEqualStrings("{card=\"R1\";key=\"Kf\";}", full.buffered());
    try t.expectEqualStrings("{card=\"r1\";key=\"Kf\";}", sem.buffered());

    full.end = 0;
    sem.end = 0;
    const eval = struct {
        fn f(_: *const anyopaque, _: u32, _: f64) error{OutOfMemory}!f64 {
            return 0;
        }
    }.f;
    try dumpValue(p, ctx, core.Temper, .{ .starts = &.{ 0, 1 }, .refs = &.{2}, .eval = eval, .ctx = &ctx }, .value);
    try t.expectEqualStrings("{starts=[2:0,1,];refs=[1:2,];eval=fn;ctx=opaque;}", full.buffered());
    try t.expectEqualStrings(full.buffered(), sem.buffered());

    // Source text: the semantic text is the full text less that one field.
    full.end = 0;
    sem.end = 0;
    try dumpValue(p, ctx, core.query.Four, .{ .f_fundamental = 1, .label = "V(b)" }, .value);
    const label = "label=\"V(b)\";";
    const at = std.mem.find(u8, full.buffered(), label).?;
    try t.expectEqualStrings(full.buffered()[0..at], sem.buffered()[0..at]);
    try t.expectEqualStrings(full.buffered()[at + label.len ..], sem.buffered()[at..]);
}

test "two spellings of one name: equal semantic hash, different full hash" {
    // Oracle: metamorphic. A legacy deck names a nested MOSFET `M.X1.M1`,
    // its translation `x1.m1`; only the semantic text may be equal.
    const t = std.testing;
    const Sha256 = std.crypto.hash.sha2.Sha256;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const ctx: Ctx = .{ .cwd = "/w/", .types = &.{"mos1"}, .scratch = arena.allocator() };
    var digests: [2][2][32]u8 = undefined;
    for ([_][]const u8{ "M.X1.M1", "x1.m1" }, &digests) |name, *d| {
        var bufs: [2][64]u8 = undefined;
        var full: Io.Writer.Hashing(Sha256) = .init(&bufs[0]);
        var sem: Io.Writer.Hashing(Sha256) = .init(&bufs[1]);
        try dumpValue(.{ .full = &full.writer, .sem = &sem.writer }, ctx, core.query.CardRef, .{ .type = @fromBackingInt(0), .index = 0, .name = name }, .value);
        try full.writer.flush();
        try sem.writer.flush();
        d.* = .{ full.hasher.finalResult(), sem.hasher.finalResult() };
    }
    try t.expect(!std.mem.eql(u8, &digests[0][0], &digests[1][0]));
    try t.expectEqualSlices(u8, &digests[0][1], &digests[1][1]);
    // A name longer than the stack buffer takes the scratch path, mapped all the same.
    var long: [600]u8 = @splat('a');
    @memcpy(long[0..5], "R.X1.");
    var out_buf: [700]u8 = undefined;
    var out: Io.Writer = .fixed(&out_buf);
    try writeName(.{ .full = null, .sem = &out }, ctx, .device, &long);
    try t.expectEqual(@as(usize, 600), out.buffered().len);
    try t.expectEqualStrings("\"x1.aaa", out.buffered()[0..7]);
}
```

d. **Commands**, from the top of the worktree, one at a time:

1. Red. `cp "$G/part1/red/prepdump_value.zig" tools/prepdump_value.zig`, then `$Q test file tools/prepdump_value.zig`. It must fail, and its output must contain exactly these lines (among others), ending `Q_EXIT=1`:
   ```
   expected:
   {type=resistor;index=3;name="x1.r1";}
   found:
   {type=resistor;index=3;name="R.X1.R1";}
   3 passed; 0 skipped; 2 failed.
   ```
2. Green. `cp "$G/part1/tools/prepdump_value.zig" tools/prepdump_value.zig`, then `sha256sum tools/prepdump_value.zig` must print `9afb9289c5dacf8a0959d065457f857aa4c7fa66eef11056aa93a634236cf9bd`, then `$Q test file tools/prepdump_value.zig` must end with:
   ```
   All 5 tests passed.
   Q_EXIT=0
   ```
3. `$Q fmt tools/prepdump_value.zig` must print `Q_EXIT=0` and name no file. (If it names the file, stop and message `spec-goldens`: do not run `$Q fix` on a staged file.)

e. **Commit.** `git add tools/prepdump_value.zig` and commit with the subject `tools: prepdump_value prints a value twice, full and semantic`.

### Step 4: `tools/golden.sh`

a. **Files.** Create `tools/golden.sh` (159 lines, mode 755).

b. **Behaviour** (its header comment, verbatim in the file, is the reference):

```
tools/golden.sh decks [DIR [EXT]]   every *.EXT (sp) under DIR, in byte order
tools/golden.sh run [--jobs N] [--zig ZIG] PREPDUMP DECKS BOUND PLAN REPORT ROWS
tools/golden.sh diff OLD.tsv NEW.tsv
tools/golden.sh pairs LEGACY.tsv LANG.tsv
tools/golden.sh --self-test
```

c. **Test.** Its own `--self-test` (function `self_test`, verbatim in the file). Oracle: a stub prepdump with known rows; the expected files, the expected `diff` names and the expected `pairs` lines are written by hand in the test.

d. **Commands.**

1. Red. `bash tools/golden.sh --self-test` before the file exists must print `bash: tools/golden.sh: No such file or directory`.
2. Green. `cp "$G/part1/tools/golden.sh" tools/golden.sh && chmod 755 tools/golden.sh`; `sha256sum tools/golden.sh` must print `b3f45f6876122f47f1f8cf43ae2a481ace0a30778bf5a532acf825cbaf68c4c9`; `bash tools/golden.sh --self-test` must print exactly `ok`.

e. **Commit.** `git add tools/golden.sh`; subject `tools: golden.sh runs prepdump per deck and compares two baselines`. After the commit `git ls-files -s tools/golden.sh` must start with `100755`.

### Step 5: `tools/gen_ladder_esp.py`, `tools/gen_pdk_esp.py`

a. **Files.** Create both (80 and 195 lines).

b. **Behaviour.**

- `python3 -I tools/gen_ladder_esp.py LEGACY.sp OUT.esp` reads `tests/conformance/tests/netlist/stress/scaling_rc_ladder_100k.sp` and writes the same ladder in the ESPice language, line for line: `.espice 1`; `.title "<the legacy title line>"`; a `*` comment as `//`; `Vin in 0 DC 0 PULSE(0 1 0 1n 1n 50n 100n)` as `Vin (in 0) vsource dc=0 pulse(0, 1V, td=0, tr=1ns, tf=1ns, pw=50ns, per=100ns)`; `R1 in n1 1k` as `R1 (in n1) resistor 1k`; `C1 n1 0 1p` as `C1 (n1 0) capacitor 1pF`; `.tran 1n 200n` as `.tran stop=200ns step=1ns`; `.end` dropped. Any other line stops it.
- `python3 -I tools/gen_pdk_esp.py SEED.spice OUT_DIR [--bins 8] [--flavors 4] [--cells 200]` writes `OUT_DIR/pdk_synth.esp.lib` and `OUT_DIR/pdk_synth.esp`: a synthetic PDK-style library in the language (two `.lib` sections; per transistor flavour a `.subckt` holding 64 subcircuit-local binned `.model` cards of about 345 parameters, three of them expressions of the instance's `l`, `w`, `mult`; cells nested four deep; one `.subckt` defined inside another) and a deck of 200 cells that reads it. Its numbers come from the corpus's sky130 subset, so every parameter name is one ESPice binds.

c. **Tests.** Each file's own `--self-test` (function `self_test`, verbatim in the file). Oracles: for the ladder, each language line written by hand from the **Legacy** entries of `docs/using/language.md`; for the library, hand counts on a two-card seed, the block structure, and two runs agreeing.

d. **Commands.**

1. Red. `python3 -I tools/gen_ladder_esp.py --self-test` before the files exist must end with `No such file or directory`.
2. Green. Copy both: `cp "$G/part1/tools/gen_ladder_esp.py" "$G/part1/tools/gen_pdk_esp.py" tools/`. `sha256sum tools/gen_ladder_esp.py tools/gen_pdk_esp.py` must print `8538b1fc5a5a1587793d8ba4091aee422c642facb493c59df45d7f2603118d65` and `f6ca91fc26900f91cda69ca14938d13a59019fe5b62cb11439d13457454107e9`. `python3 -I tools/gen_ladder_esp.py --self-test` must print exactly `ok`. `python3 -I tools/gen_pdk_esp.py --self-test` must end with the line `ok`.
3. The real outputs (inside the worktree; `zig-out/` is ignored by git):
   ```
   mkdir -p zig-out/gen
   python3 -I tools/gen_ladder_esp.py tests/conformance/tests/netlist/stress/scaling_rc_ladder_100k.sp zig-out/gen/ladder_100k.esp
   python3 -I tools/gen_pdk_esp.py tests/conformance/tests/netlist/regression/ota_buffer_large_step.assets/sky130_fet01v8_tt.spice zig-out/gen
   sha256sum zig-out/gen/ladder_100k.esp zig-out/gen/pdk_synth.esp.lib zig-out/gen/pdk_synth.esp
   ```
   must print, in this order:
   ```
   200006 legacy lines -> 200006 lines
   pdk_synth.esp.lib: 5512570 bytes, 60064 lines
   pdk_synth.esp: 9536 bytes, 307 lines
   343 parameters per n card, 286 per p card; 512 model cards per section
   5ed9260e0517c31b984791a3274e59891225db2ffef07c5b5a12bf9cd6995d7b  zig-out/gen/ladder_100k.esp
   3d826d2e79f9429b4c6a2ad4da70b9552dadfaf6313548a093d3ed7586ab3f58  zig-out/gen/pdk_synth.esp.lib
   0dd7cdfe12895e4862e19b1e092e98f5cc6e125a49fd7c75df51f8f618291f28  zig-out/gen/pdk_synth.esp
   ```
   Then `rm -r zig-out/gen` and remove any `tools/__pycache__` the runs left. `git status --short` must show the two new files only.

e. **Commit.** `git add tools/gen_ladder_esp.py tools/gen_pdk_esp.py`; subject `tools: generators of the RC ladder and of a PDK-style library in the ESPice language`.

### Step 6: `tools/prepdump_rows.zig`, `tools/prepdump.zig`, and the three insertions

These two files import the `netlist` and `frontend` modules, so no `$Q test` or `$Q check` reaches them: you copy them and the build lane compiles them (PART 2, L1). Do not try to compile them.

a. **Files.** Create `tools/prepdump_rows.zig` (125 lines) and `tools/prepdump.zig` (368 lines). Modify `build.zig`, `TESTING.md`, `CHANGELOGS.md`: one insertion each.

b. **Public items, verbatim.**

```zig
// tools/prepdump_rows.zig
/// Reads the deck at `path` as `frontend.prepare` does, up to the first
/// stage, and writes per run `run <k>:` and one line `<tag>: tok|tok|...`
/// per `.model` card and per card of a `.subckt` block, nested ones
/// included, reached by an instance or not. `full` gets the tokens as
/// read; `sem` gets them without what is only spelling (`semLine`).
/// Returns the markers of the deck's text. Fails with the reader's error,
/// the rows before it written; everything it allocates is in `scratch`.
pub fn dumpRows(io: Io, scratch: Allocator, path: []const u8, full: ?*Io.Writer, sem: ?*Io.Writer) !Markers;

// tools/prepdump.zig
/// Log lines go into the deck's dumps instead of stderr.
pub const std_options: std.Options = .{ .logFn = captureLog };

/// `prepdump [--zig ZIG] [--text bound|plan|report|rows [--semantic]] [--fields] DECK...`.
/// One row per deck on stdout, in argument order, tab-separated: the path;
/// `ok` or the front end's `error.Name`; the exemption markers
/// (prepdump_text.zig `Markers`, `-` for none); then the SHA-256 of the
/// full and of the semantic text of the bound, plan, report and rows dumps,
/// eight hashes. `--text` writes that dump's full text instead, after a
/// `== path` line, and with `--semantic` its semantic text. `--fields`
/// prints which dump holds each `core.Deck` field and the class of every
/// field that is not a plain value, and reads no deck. `--zig` names the
/// compiler a deck's `.hdl` models build with; without it, `zig` on PATH.
/// Run it from the build root, where the `.hdl` loader finds its sources.
/// Fails on a bad argument, an unwritable stdout or out of memory, never
/// on a deck: a deck's error is part of its dumps.
pub fn main(init: std.process.Init) !void;
```

c. **The insertions.** `git apply "$G/part1/modify.patch"` makes all three. They are:

`build.zig`: in `pub fn build`, between the line that begins `    b.step("nldump", "Install nldump, the reader's golden:` and the line `    checkModuleGraph(b, exe.root_module);` there is one empty line. Insert after that empty line (so the block ends with its own empty line before `checkModuleGraph`):

```zig
    // The golden of binding and planning, and the oracle that compares two
    // input texts for one circuit (TESTING.md): `prepdump DECK...` prints
    // one row per deck, the full and the semantic hash of its bound
    // circuit, plan, report and unreached rows. Test-root `.hdl` paths
    // (HdlPaths), so it runs from the build root and is the same bytes in
    // every worktree. `zig build goldens` runs it over the corpus, one
    // process per deck (tools/golden.sh), and reruns when it or a corpus
    // file changes; the `.hdl` loader's build cache under /tmp is the one
    // undeclared thing it reads and writes.
    const prepdump_imports = [_]Import{
        .{ .name = "core", .module = g.core },
        .{ .name = "netlist", .module = g.netlist },
        .{ .name = "frontend", .module = g.tests.frontend },
    };
    // Its leaves have tests of their own, without the device objects.
    for ([_]*Build.Step.Run{
        t.run(M.make(b.path("tools/flat_name.zig"), &.{}), &.{}, false),
        t.run(M.make(b.path("tools/prepdump_text.zig"), &.{}), &.{}, false),
        t.run(M.make(b.path("tools/prepdump_value.zig"), prepdump_imports[0..1]), &.{}, false),
    }) |r| test_step.dependOn(&r.step);
    const prepdump_mod = M.make(b.path("tools/prepdump.zig"), &prepdump_imports);
    prepdump_mod.link_libc = true;
    for (g.objs) |o| prepdump_mod.addObject(o);
    const prepdump = b.addExecutable(.{ .name = "prepdump", .root_module = prepdump_mod, .use_llvm = exe.use_llvm, .use_lld = exe.use_lld });
    b.step("prepdump", "Install prepdump: the hashes of a deck's bound circuit, plan, report and unreached rows").dependOn(&b.addInstallArtifact(prepdump, .{}).step);
    // Type-checked alone and without a binary, as a test root is (`check-<root>`).
    const prepdump_check_mod = M.make(b.path("tools/prepdump.zig"), &prepdump_imports);
    prepdump_check_mod.link_libc = true;
    const prepdump_check = b.addExecutable(.{ .name = "check", .root_module = prepdump_check_mod, .use_llvm = false });
    t.check.dependOn(&prepdump_check.step);
    b.step("check-tools-prepdump", "Type-check tools/prepdump.zig alone (the edit loop)").dependOn(&prepdump_check.step);
    const goldens = b.addSystemCommand(&.{"bash"});
    goldens.setCwd(b.path("."));
    goldens.addFileArg(b.path("tools/golden.sh"));
    goldens.addArgs(&.{ "run", "--zig", b.graph.zig_exe });
    goldens.addArtifactArg2(prepdump, .{});
    goldens.addArg("tests/conformance/tests/netlist");
    for (test_data) |f| goldens.addFileInput(f);
    const goldens_step = b.step("goldens", "Write zig-out/golden/golden-{bound,plan,report,rows}.tsv: prepdump over the SPICE corpus");
    for ([_][]const u8{ "bound", "plan", "report", "rows" }) |dump| {
        const file = goldens.addOutputFileArg2(b.fmt("golden-{s}.tsv", .{dump}), .{});
        goldens_step.dependOn(&b.addInstallFile(file, b.fmt("golden/golden-{s}.tsv", .{dump})).step);
    }

```

`TESTING.md`: insert these two table rows immediately before the row that begins `| A per-instance compile cache keyed wrong:`:

```
| A binder or planner refactor changing the circuit a deck binds to, the plan the analyses get or the report the output gets | the front end before the change: the SHA-256 of every deck's dumped bound circuit (nodes, matrix pattern, batches, each instance's card name, rows and parameter bits), plan and report (every `core.Deck` field, each in one of the two; `Temper.eval`'s values; the nested runs) and of the cards elaboration may never reach (every `.model` card, every `.subckt` block), error and log lines included, byte for byte over the corpus, one process per deck so a crash is a row | golden, before and after by hand (`zig build goldens`, then `tools/golden.sh diff OLD NEW`; `prepdump --text bound`, `plan`, `report` or `rows` prints a deck's dump; `tools/golden.sh --self-test`) | `tools/prepdump.zig`, `tools/golden.sh` |
| The same circuit read from another text (a legacy deck and its translation into the ESPice language; one deck through two readers) binding, planning or reporting differently | the other text's dumps, by their semantic SHA-256: the same four dumps without what is only spelling (the title, a `.four`/`.fft` plot label, the log; `prepdump --fields` lists every field's class) and with every name in lower case and in path form, `flat_name.flatName` (`m.x1.m1` is `x1.m1`, `i(v.x1.vs)` is `i(x1.vs)`), the one map a recorded expectation's vector names take too. Required equal for every pair but the decks whose text uses `.vec`, a `PAT` source, a `POLY` form or an R, C or L that reads the circuit, which the tool marks and prints by name on every run: their own numeric expectation is their oracle | differential (twin), by hand (`tools/golden.sh pairs LEGACY NEW`); the map on the names of a hierarchical deck, and the markers on hand-written cards, in every build | `tools/flat_name.zig`, `tools/prepdump_text.zig`, `tools/prepdump_value.zig` (`test-tools-flat_name`, `test-tools-prepdump_text`, `test-tools-prepdump_value`), `tools/golden.sh` |
```

`CHANGELOGS.md`: insert this line immediately before the line that begins `- ESPice has its own netlist language, chosen per file by a first line`:

```
- `zig build goldens` writes `zig-out/golden/golden-bound.tsv`, `golden-plan.tsv`, `golden-report.tsv` and `golden-rows.tsv`: for every corpus deck, the SHA-256 of a text dump of the circuit it binds to, of the plan its analyses get, of the report its output gets and of the cards elaboration may never reach (`tools/prepdump.zig`, one process per deck through `tools/golden.sh`). Each dump has a second, semantic hash that leaves out spelling and holds names in path form (`tools/flat_name.zig`: `m.x1.m1` is `x1.m1`), so `tools/golden.sh pairs` compares a legacy deck with its translation into the language, and `tools/golden.sh diff` one reader before and after a change. No behaviour changes.
```

d. **Commands.**

1. `cp "$G/part1/tools/prepdump_rows.zig" "$G/part1/tools/prepdump.zig" tools/`; `sha256sum tools/prepdump_rows.zig tools/prepdump.zig` must print `27e3bdee1f03c233fa7171e6df776c019e86b94812268f408987d9e938f0aed8` and `c502ac7362dc18b9fa85e1eb015764c18762d5433193c932954e15398579ef8a`.
2. `git apply --check "$G/part1/modify.patch"` must print nothing; then `git apply "$G/part1/modify.patch"`. `git diff --stat` must end with ` 3 files changed, 47 insertions(+)`.
3. `$Q fmt tools/prepdump_rows.zig tools/prepdump.zig build.zig` must print `Q_EXIT=0` and name no file.
4. `$Q check core` must end with `Q_EXIT=0`. It type-checks `src/core` only, but to do so it compiles and configures the edited `build.zig`: a mistake in the insertion fails here with a `build.zig:` line. (There is no red run for this step: nothing in it can be tested without the device objects. The build lane's L1 is its test.)
5. `git status --short` must print exactly:
   ```
    M CHANGELOGS.md
    M TESTING.md
    M build.zig
   ?? tools/prepdump.zig
   ?? tools/prepdump_rows.zig
   ```

e. **Commit.** `git add CHANGELOGS.md TESTING.md build.zig tools/prepdump.zig tools/prepdump_rows.zig`; subject `goldens: prepdump hashes each deck's bound circuit, plan, report and unreached rows; zig build goldens runs it over the corpus`. Then `git status --short` prints nothing and `git log --oneline b788538d..HEAD` shows six commits. Do not push.

### Final report of PART 1

As `RULES.md` says (to main). Add one line: `PART 2 can start: worktree ../ESPice-fe-goldens at <HEAD hash>`.

# PART 2: build lane (`verify-runner`)

Run in `../ESPice-fe-goldens` itself, after PART 1's six commits. Never `zig build test`, never a whole-tree check. Each step is one script under `$G/part2`; it sources `env.sh` (paths, the memory and disk guard of `q`: 8 GB and 60 GB, 16 GB before the two release builds; the same build lock as `q`, `handoff/quick/zig.lock`). Every result goes under `S=handoff/step0`. A step passed only if its output ends with its `L<n> OK` line and the shell's exit status is 0; `WAIT` (exit 3) means run the same step again in 5 minutes; `STOP` or any other ending means stop, keep the output, and report it to main with the step name. Run a long step as

```
G=handoff/spec/G-ref; S=handoff/step0; bash "$G/part2/L4-goldens.sh" > "$S/L4.log" 2>&1; echo "exit=$?" >> "$S/L4.log"
```

| Step | Command (`bash "$G/part2/<script>"`) | What it runs | Expect | Passes when the output ends with |
|---|---|---|---|---|
| L1 | `L1-check.sh` | `zig build check-tools-flat_name check-tools-prepdump_text check-tools-prepdump_value check-tools-prepdump -Doptimize=Debug -Dgpu=false -Dcuda-arch=none -Dhip-arch=none`, then `zig build test-tools-flat_name test-tools-prepdump_text test-tools-prepdump_value` with the same flags | seconds to minutes; no device-object link | `CHECK OK`, `LEAF TESTS OK`, `L1 OK` |
| L2 | `L2-build.sh` | `zig build nldump prepdump` (same flags): prepdump links every device object once, a multi-GB binary; then `stub_check.sh` | 5 to 30 min | `STUB OUTPUT IDENTICAL`, `L2 OK` |
| L3 | `L3-example.sh` | the real tool on `docs/examples/divider.sp`, on the hierarchical `opamp_subckt.sp`, and on the 23 legacy/language twins of `docs/examples` | under 5 min | `FIELDS MATCH`; the divider's row (its second column is `ok`); `FORMAT OK x 8, ROW MATCHES TEXT x 8`; `NAME MAP OK: 5 cards of x1`; `twins: 23`; four times `IDENTICAL`; `L3 OK` |
| L4 | `L4-goldens.sh` | `zig build goldens` (same flags): `tools/golden.sh run` over the 1097 corpus decks, one process per deck, one at a time | 15 to 90 min | `decks: 1097 (04d78d7823dc9dfa)`, `DECKS MATCH VERDICTS`, four `golden-<dump>.tsv: 1097 rows, sha256 ...` lines, `ROWS MATCH EXPECTED`, `EXEMPT LIST MATCHES: 19 decks`, the status counts, `L4 OK` |
| L5 | `L5-determinism.sh` | `tools/golden.sh run --jobs 1`, then `--jobs 8`, with the installed binary; `tools/golden.sh diff` eight times | 20 to 120 min | eight times `IDENTICAL`; `L5 OK: 8 x IDENTICAL` |
| L6 | `L6-netlist.sh` | `nldump --out golden-netlist.tsv --list decks.txt`; `reader_refactor.py mutants ... 3`; nldump over the mutants | 2 to 20 min | `golden-netlist.tsv: 1097 rows ...`, `3291 mutants`, `mutants.txt: a9f043771a2f9c6191507c64bb1a9d9c38683f17e40dc26a2960c44323eb7ee5`, `golden-netlist-mutants.tsv: 3291 rows ...`, `L6 OK` |
| L7 | `L7-timings.sh` | `zig build exe -Doptimize=ReleaseFast -Dgpu=false -Dcuda-arch=none -Dhip-arch=none --prefix $S/fast`; both generators; 21 timed `espice --plan --timing-in-depth` runs on four decks | the build: 12 to 20 min cold; the runs: 2 min | `GENERATED DECKS MATCH`, a table of four rows, `failed decks: none`, `L7 OK` |
| L8 | `L8-profile.sh` (last; only when main asks for the function tables) | the same build with `-Ddebug-info=true --prefix $S/prof` (about three times the LLVM time), then `perf record` on eight decks | 40 to 150 min | a table of eight rows, `failed decks: none`, `L8 OK` |
| L9 | `L9-report.sh` | prints the two reports (GOLDENS, PROFILE) from what was measured | seconds | `L9 OK`; relay its whole output to main |

Decision rules, where a step's result is not simply pass or fail:

- **L1 fails to compile.** The error names `tools/prepdump.zig`, `tools/prepdump_rows.zig` or `build.zig` (the three things PART 1 could not compile). Report the full error text to main and to `spec-goldens`; fix nothing. The only fix the lane may apply is one `spec-goldens` sends back as exact old text and new text, committed with the subject it gives; after it, L2's `STUB OUTPUT IDENTICAL` proves the fix changed no output byte.
- **L3.** A `STOP:` line, a `check_format.sh` complaint, or `TWINS DIFFER`: report the output; the real dumps are in `$S/out/`. A twin difference is a finding about the semantic rules or about the twins, not something to fix.
- **L4.** A `CRASH:<n>` status is a finding, not a failure. `ROWS MATCH EXPECTED` or `EXEMPT LIST MATCHES` failing means the row dump or the markers of this build differ from the spec author's run: report `cmp`'s line. If no deck under `hdl/` is `ok`, the `.hdl` loader could not run its compiler: say so first in the report.
- **L5.** Where a comparison is not `IDENTICAL`, deck paths are printed and the step exits 1: report them, fix nothing, go on to L6.
- **L7, L8.** `failed decks: <names>`: report them with the error lines above; the other rows are valid. `ladder_100k_legacy` and `ladder_100k_language` are the pair the one-pass reader is measured against; `pdk_synth_language` is the library case. If the release build fails or is killed, run it once more with 16 GB available; if it fails again, report and go on to L9.
- **Do not rebuild anything between L4 and the end of L5.**

What L7's two baseline timings are: for each deck, the median over 21 runs of the lap `frontend (source, parsing, HDL)` and of the lap `Problem creation (expansion, binding, topology)`, with the fastest and slowest run and the load average when the runs started. Runs are pinned with `taskset -c 0-15`; pinned to one busy core the same run took four times as long (§0.1).

L8's method, for the record: `kernel.perf_event_paranoid` is 2, so only user-space cycles are sampled (`cpu_core/cycles/u`); perf's own source lines and binutils `addr2line` cannot read Zig's DWARF 5 line tables (`unknown format content type 8193`), so `profile_stages.py` resolves every address with `llvm-addr2line -e BIN -a -f -i`; `--call-graph dwarf` returned empty chains for a Zig binary, so call paths come from `--call-graph lbr`, which needs the P-cores. The stage of a sample is decided by the source path of its address; the patterns are the `STAGES` and `ALLOC` tables at the top of `profile_stages.py` (lexing: `src/frontend/{tokenizer,Parse,Ast}.zig`, `lang/lexer.zig`; new-language lowering: `src/frontend/lang/`; expressions: `src/frontend/Parse/expr*`; reading and elaboration: `src/frontend/Netlist/`; source expansion: `src/frontend/source*`; binding: `src/frontend/Circuit*`; planning: `src/frontend/Jobs*`; the device module; allocator, memcpy and hashing; other). Decks: the ladder pair, the PDK deck, `sweep_opamp_wl_5000`, `scaling_inverter_chain_4k`, `scaling_resistor_grid_100x100`, and `regression/ota_buffer_large_step.sp`, the corpus deck that leans hardest on `.include` and subcircuit-local `.model` cards (`c7552_ihp`, which a comment in `reader_models.zig` names, is not in the corpus; the corpus has no deck in the ESPice language at all).

# A. Formats and rules (reference for both parts)

## A.1 The row prepdump prints

```
prepdump [--zig ZIG] [--text bound|plan|report|rows [--semantic]] [--fields] DECK...
```

One row per deck on stdout, tab-separated, 11 columns: `path`, `status` (`ok` or the front end's `error.Name`), `markers` (`-`, or a comma list of `vec`, `pat`, `poly`, `rcl`), then the SHA-256 (64 hex digits) of `bound` full, `bound` semantic, `plan` full, `plan` semantic, `report` full, `report` semantic, `rows` full, `rows` semantic. Each hash equals `sha256sum` of the matching `--text` output without its first line (`== path`). `tools/golden.sh run` splits the rows into four files, each row `path<TAB>full<TAB>semantic<TAB>status<TAB>markers`; a deck whose process wrote no row gets `path<TAB>-<TAB>-<TAB>CRASH:<exit status><TAB>?` (134 abort, 139 segfault, 124 the 900 s timeout).

## A.2 The four dumps

- **bound** (per run): `run <id>:`; `circuit n=<d> nnz=<d> has_charge=<t|f> has_state_q=<t|f> linear=<t|f> needs_tran_op=<t|f> vpi=<t|f>`; one `node <row> <v|i> "<name>"` per matrix row (`i` marks a branch-current row); `col_ptr=`, `row_idx=`, `diag_slots=`, `ac_dyn_slots=`, `param_starts=`, `bbd=`; per batch `batch <k> <type> count=<d> n_u=<d> has_charge=<t|f> has_const_jacobian=<t|f> digital=<t|f> fields=<d>`; per instance, in frozen order, `<type>[<i>] "<card name>" rows=[<n_u>:...]` (a grounded unknown prints as `n`), then one `<type>[<i>].<param>=<f64 bits>` per parameter of `Hooks.param_layout`.
- **plan** (per run): every `core.Deck` field that is not the report's, in declaration order, by reflection, one per line as `<field>=<value>`, a slice of structs or unions as `<field>.len=<n>` and one `<field>[<i>]=<row>` line per row; then `temper.eval[<k>]=<bits>,<bits>,<bits>,` (`Temper.eval` at -40, 27 and 125 degC) when the deck has a temper table; then `tuning=<t|f>`, `sss=[...]`, `tuner=null` or `tuner.card=`, `tuner.bases=<count>`, `tuner.names=`, `tuner.initial=`, `tuner.results=`, `tuner.method=`, `tuner.options=`; `wcd=null` or `wcd.stepped=`, `wcd.bases=<count>`, `wcd.labels=`. Its fields, in order: `source_node source_branch output_node ac_drive n_devices ic uic_ic nodeset op_guess warm_op deck_tol deck_temp deck_method queries bindings ac_overrides noise_gaps topology temper variants mosra soa tuning sss tuner wcd`.
- **report** (per run): the `core.Deck` fields the output is handed, the same way. In order: `probes probe_labels title cards card_names measures save_op stims opvars opvar_probes opvar_labels emir_ports em_recovery card_models emir_file`. (`probes` and `probe_labels` already carry the `.save` selection: the planner narrows them. `opvars`, `opvar_probes`, `opvar_labels` are the device-variable columns; `cards`, `card_names`, `card_models` the card names.) Every `core.Deck` field is in exactly one of plan and report; a field added later lands in plan without an edit.
- **rows** (per `.alter` run, `run <k>:`): one line `<tag>: tok|tok|...` per card the reader's first stage hands on (after lowering and includes) that elaboration may never reach: every `.model` card and every card of a `.subckt` block, nested ones included, instantiated or not.
- Nested `Prepared.runs` (bound, plan, report): the main run is `run main:`, its k-th nested run `run main.<k>:`, that run's j-th `run main.<k>.<j>:`, depth-first, at most two levels.
- **Ending.** When the stage failed, the line `error.<Name>` (in both texts; nothing before it for bound, plan and report; the rows read so far before it for rows). Then, in the full text only, `log:` and every `std.log` line of that stage. The `.hdl` loader's compile messages go to stderr and are in no dump.

## A.3 How a value prints (`dumpValue`)

| Value | Printed as |
|---|---|
| `bool` | `t` or `f` |
| integer | decimal |
| float | its 64 bits in lowercase hex, no leading zeros (`1.0` is `3ff0000000000000`, `0.0` is `0`, `-0.0` is `8000000000000000`) |
| `[]const u8` | `"` + the bytes, non-ASCII as `\xNN`, the work directory and its `/` dropped wherever they appear + `"` |
| any other slice | `[<len>:` each element then `,` ... `]`, in order |
| array | `[` each element then `,` ... `]` |
| enum | its tag name; a value with no tag as its decimal number |
| `core.DeviceType` | the library's name of the type (`Library.names`), `unset` for the sentinel; never the id |
| optional | the value, or `null` |
| tagged union | `<tag>(` payload `)`; a payload-less tag is `<tag>()` |
| struct | `{` then `<field>=<value>;` per field in declaration order, by reflection, then `}` |
| pointer to a function | the word `fn` (`core.Temper.eval`) |
| pointer to `anyopaque` | the word `opaque` (`core.Temper.ctx`) |
| anything else | a compile error `prepdump: no dump for <type>`: a new field forces a decision |

No address is ever printed. Function-pointer and `anyopaque` fields found in everything reachable from `core.Deck`: exactly those two.

## A.4 Full and semantic

The **full** text holds everything above. The **semantic** text is the same text with three differences, so that two input texts for one circuit (a legacy deck and its translation into the language; one deck through two readers) compare equal by it:

1. **Left out** (the field's `name=value;`, or its whole line, is absent): source text as written and labels that echo it, class `text` below: `core.Deck.title`, `core.query.Four.label`, `core.query.Fft.label`; and the whole `log:` section (log lines quote cards).
2. **Names** are written through `flat_name.flatName` and then in ASCII lower case. Which fields are names, and of which kind:

| Field | Class |
|---|---|
| `core.Deck.title` | text |
| `core.Deck.probe_labels` | vector |
| `core.Deck.opvar_labels` | vector |
| `core.Stim.nodes` | node |
| `core.Topology.dc_loop` | device |
| `core.Topology.cutset` | node |
| `core.Topology.no_dc_path` | node |
| `core.Variants.labels` | vector |
| `core.Mosra.names` | device |
| `core.SoaLimit.name` | device |
| `core.SoaLimit.pos` | vector |
| `core.SoaLimit.neg` | vector |
| `core.QueryBindings.v_names` | device |
| `core.QueryBindings.i_names` | device |
| `core.OpVar.label` | vector |
| `core.NoiseGap.card` | device |
| `core.MeasureClause.vec` | vector |
| `core.MeasureClause.vec2` | vector |
| `core.MeasureOp.vector` | vector |
| `query.core.query.CardRef.name` | device |
| `query.core.query.CardNames.names` | device |
| `query.core.query.Four.label` | text |
| `query.core.query.Fft.label` | text |
| `query.core.query.XfSource.name` | device |
| `query.core.query.Sens.AcSource.name` | device |
| `query.core.query.Variations.labels` | vector |
| the node lines and the card names of the bound dump | node, device |
| `wcd.labels` | vector |

3. Every other string (a parameter name, a measure's name, a file name, a variant label's value part) is a `value`: the same bytes in both texts.

**In neither text:** `Temper.eval` and `Temper.ctx` beyond the words `fn` and `opaque` (the `temper.eval[k]=` lines pin the function's values instead); `tuner.planner`, `tuner.spec`, the contents of `tuner.bases`; `wcd.planner`, `wcd.spec`, `wcd.keys`, `wcd.sampler`, `wcd.z`, the contents of `wcd.bases` (the `line` text of the `.wcd` and optimizer cards lives there and in the netlist-level `Analysis.line` and `Mosra.line`, which reach a dump only through the log); `tuning` beyond its presence; of the frozen `Circuit`: `allocator`, `intern_bytes`/`intern_offs` (the node lines print each name), `column_order`, and each batch's `ctx`, `eval`, `eval_newton`, `sim_offset`, `type_name`, `hooks`; VerA's internal Model fields whose names end in `__` (`temperature__`, `nom_temp__`, `gmin__`) and non-f64 parameters, which `param_layout` does not list.

`prepdump --fields` prints the dump of every `core.Deck` field and every row of the class table, from the tool's own tables; `$G/part2/expect/fields.txt` is that output for the staged sources.

## A.5 The name rule (`flat_name.flatName`)

- **Case.** Names of nodes, instances, models, subcircuits and parameters ignore case in both dialects (`docs/using/language.md`, "Case"); the semantic text is lower case.
- **The legacy letter prefix.** The legacy reader names a device inside a subcircuit `<element letter>.<instance path>.<name>` (`m.x1.m1`; for a free-named device of the language, `r.x1.xc.load`); a top-level device has no prefix, and a node never has one (`x1.n1`). The language's name is the instance path joined by dots, nothing before it (`x1.m1`).
- **The map**, one function for every element letter: a device name whose first dot-separated segment is one ASCII letter and which has three or more segments loses that letter and its dot. A node name is unchanged unless it holds `#` (a device's own node, `v.x1.vp#res`): then the part before the `#` follows the device rule. A vector is split at every byte that is not a letter, a digit or one of `_ . $ #`; a piece inside `v(...)` follows the node rule, any other piece the device rule, after a leading `onoise_` or `inoise_`. So `i(v.x1.vs)` is `i(x1.vs)`, `@m.x1.m1[gm]` is `@x1.m1[gm]`, `v(x1.n1)` is unchanged.
- **Its limit.** A top-level card or a bare node whose own name starts `<letter>.` and has three segments cannot be told from a flattened device and is mapped too.
- **Its test on a hierarchical deck:** step 1's first test (the names the legacy reader gives `docs/examples/opamp_subckt.sp`, read off `nldump --text`), and L3 on the real dump of that deck.

## A.6 The exemption markers (`prepdump_text.scan`)

Dump equality between a legacy deck and its translation is required for every deck except those whose text uses one of four constructs that leave the language and that the translator rewrites into another structure (`pwl`, `bsource`): for those, the deck's own numeric expectation is the oracle. The tool computes the markers from the legacy deck's text (the lowered top file, then each run's text after includes; a `+` line belongs to the card above it; the title line is no card):

| Marker | Set by |
|---|---|
| `vec` | a `.vec` card in the deck file itself |
| `pat` | a V or I card with `pat` followed by `(` |
| `poly` | any card with `poly` followed by `(` |
| `rcl` | an R, C or L card whose text after its two nodes reads `v(`, `i(`, `time`, `temper` or `hertz` as a whole word (the reader's own `bTransformationWanted`), or a C card with `q=` |

Text only: a card of a subcircuit no instance reaches counts. `tools/golden.sh pairs` prints every exempt deck on every run (`EXEMPT <path> <markers>`), never skips one silently, and prints a deck without a partner as `UNPAIRED`. At the base commit 19 corpus decks carry a marker:

| Deck (under `tests/conformance/tests/netlist/`) | Markers |
|---|---|
| `ac/behavioural_capacitor_gf180_mim.sp` | rcl |
| `dc/behavioural_resistor.sp` | rcl |
| `dc/behavioural_resistor_gf180.sp` | rcl |
| `dc/bsource_split.sp` | rcl |
| `hspice/behavioural_capacitor_ctype0.sp` | rcl |
| `hspice/behavioural_capacitor_ctype1.sp` | rcl |
| `hspice/behavioural_inductor_ltype.sp` | rcl |
| `hspice/behavioural_resistor.sp` | rcl |
| `hspice/behavioural_sources.sp` | poly |
| `hspice/pattern_source.sp` | pat |
| `hspice/pattern_source_ngspice.sp` | pat |
| `hspice/vec_stim.sp` | vec |
| `hspice/vec_stim_ngspice.sp` | vec |
| `noise/behavioural_resistor_noiseless.sp` | rcl |
| `noise/behavioural_resistor_noisy.sp` | rcl |
| `phasenoise/varactor_flicker.sp` | rcl |
| `regression/asrc_tc_2.sp` | rcl |
| `tran/behavioural_capacitor.sp` | rcl |
| `tran/behavioural_inductor.sp` | rcl |

## A.7 The row dump's semantic rules

A token loses one enclosing `{}`, `''` or `""`, and a number is `#` and its f64 bits (`1k`, `1000`, `1e3` are one token; `2n3904` is a name); `.ends` loses the name after it; a device card's head `<letter>@name` or `?@name` is `name`, and a `?@` card loses the parentheses around its ports; a `.model` card loses `(`, `)` and a `level=1` pair, and when what follows its type is `key = value` triples alone they are sorted by key. Measured on the 23 twins of `docs/examples` with the real reader: without these rules 7 pairs differ (the three kinds: parentheses around a model's parameters, an explicit `level=1`, the name after `.ends`); with them none does.

## A.8 What is valid for how long

`golden-bound.tsv`, `golden-plan.tsv`, `golden-report.tsv`, `golden-rows.tsv` are the migration oracle: the one-pass reader is compared with them by the semantic column. `golden-netlist.tsv` and `golden-netlist-mutants.tsv` (L6) are the legacy reader's own golden: **valid only while the legacy reader exists**. Hashes compare only between builds with the same flags (Debug logs and Debug arithmetic are part of the dumps).

# 2. Not in this spec

- **How the one-pass reader prints its rows.** Today's rows are legacy cards (the language is lowered to them). The new reader has no legacy cards; whether its row dump prints the same normalized tokens or the comparison changes form is a decision for the section that writes it.
- **Applying `flatName` in the corpus runner** (`tests/test_correctness.zig`) to the vector names of `.expected.json`: nothing prints path names yet, so there is nothing to map today. The function is ready; the runner would import `tools/flat_name.zig` as a module.
- **A translated corpus.** `pairs` is exercised on the 23 twins of `docs/examples` only; the corpus's translation comes from the external translator.
- **The values ending in `__`** (`temperature__`, `nom_temp__`) in the bound dump: they need a device ABI hook.

# 3. Stop rules, restated

- Implementer: a command's output differs from the step's text, a sha256 differs, `$Q` runs over 60 s, a signature or a staged file seems wrong, anything is unclear -> stop, message `spec-goldens` with the exact command and its full output, wait. Never improvise, never edit a staged file, never change a test, never run `zig` or `nix`, never push.
- Build lane: a step that does not end in its `L<n> OK` line -> stop that step, report its output to main (and compile errors to `spec-goldens`), continue only where the decision rules above say so. Never fix code, never push.
