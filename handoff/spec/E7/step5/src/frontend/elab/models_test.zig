//! Tests of the elaborator's models, `models.zig` and `variants.zig`,
//! through `elaborate` over decks read by the reader, with the table
//! `testing.fakes` (rows 19 to 25 are its models). Oracles: the guide,
//! docs/using/language.md "Models" and "Subcircuits"; the binder's
//! `polarityWrite` (src/device/catalog/binder.zig:129); the legacy rules
//! the elaborator replaces, each cited where a test uses it:
//! src/frontend/lang/model.zig:95-126 (`type=` and `level=` codes),
//! src/frontend/Circuit/net_devices.zig:203-208 (`to_mfactor`),
//! net_cards.zig:86-89 (keys a card binds only where its device declares
//! them), the legacy reader's `boundCard` (a card is checked on first use)
//! and reader_models.zig `localRow`, `readModel` (one card per distinct
//! local value set, named as the `.model`); handoff/README.md decision 9 (a
//! modelled device takes the product of the multipliers above it); a
//! failing allocator. Every deck has an instance naming each model it
//! checks: a model's problems are reported on first use. `R0` comes first
//! so no reported name has id 0. A literal is compared to 1e-15 relative,
//! the reader's own accuracy; a whole number exactly.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const esp = @import("../esp/root.zig");
const read = @import("../esp/testing.zig").read;
const Want = @import("../esp/testing.zig").Want;
const elab = @import("root.zig");
const declare = @import("declare.zig");
const template = @import("template.zig");
const expand = @import("expand.zig");
const variants = @import("variants.zig");
const fakes = @import("testing.zig").fakes;
const Allocator = std.mem.Allocator;
const Design = core.Design;

/// The rows of `testing.fakes` the tests name.
const fdiode = 19;
const fbjt = 20;
const fmos = 21;
const fhfet = 22;
const fvar = 23;
const fbsim4 = 25;

/// The local-model deck of the two variant tests: X1 and X3 give `dl`
/// one value set, X2 another.
const local_deck =
    \\R0 (n0 0) resistor r=1
    \\.subckt cell (a) is_p=1e-14 {
    \\    .model dl diode is=is_p
    \\    D1 (a 0) dl
    \\}
    \\X1 (p) cell
    \\X2 (q) cell is_p=1e-15
    \\X3 (r) cell is_p=1e-14
    \\
;

/// Two bins of base `nch` (tests 10 and 13): lengths 0 to 1u and 1u to
/// 10u, widths to 10u.
const bins =
    \\R0 (n0 0) resistor r=1
    \\.model nch.1 mos1 type=n lmin=0 lmax=1u wmin=0 wmax=10u kp=1e-4
    \\.model nch.2 mos1 type=n lmin=1u lmax=10u wmin=0 wmax=10u kp=2e-4
    \\
;

/// `bins` on the BSIM4 row (test 11), whose instances take `nf` and
/// whose model takes the bounds as its own writes.
const bins4 =
    \\R0 (n0 0) resistor r=1
    \\.model nch.1 bsim4 type=n lmin=0 lmax=1u wmin=0 wmax=10u u0=0.04
    \\.model nch.2 bsim4 type=n lmin=1u lmax=10u wmin=0 wmax=10u u0=0.05
    \\
;

/// An allocator over `child` whose allocation number `fail` (from 0)
/// alone fails; it never resizes, so a growing list allocates anew.
const FailOnce = struct {
    child: Allocator,
    fail: usize,
    n: usize = 0,

    fn allocator(f: *FailOnce) Allocator {
        return .{ .ptr = f, .vtable = &.{ .alloc = alloc, .resize = Allocator.noResize, .remap = Allocator.noRemap, .free = Allocator.noFree } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const f: *FailOnce = @ptrCast(@alignCast(ctx));
        f.n += 1;
        return if (f.n - 1 == f.fail) null else f.child.rawAlloc(len, alignment, ret);
    }
};

/// A key's name and its value.
const Write = struct { []const u8, f64 };

// ---- private ----

/// Reads and elaborates `src`, and compares its problems with `want`,
/// row by row. The deck reads with no problem.
fn expectProblems(src: []const u8, want: []const Want) !void {
    var g = try read(src);
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    var have: std.ArrayList(u8) = .empty;
    var need: std.ArrayList(u8) = .empty;
    for (e.diags) |x| try have.print(a, "{t}@{d}:{s}\n", .{ x.code, x.at, if (x.arg == 0) "" else g.deck.names.str(@fromBackingInt(x.arg)) });
    for (want) |w| try need.print(a, "{t}@{d}:{s}\n", .{ w.code, std.mem.find(u8, src, w.at).?, w.arg });
    try testing.expectEqualStrings(need.items, have.items);
}

/// The writes of rows `first..end` of `d` as `key:value` words, each key
/// by its name on row `dev` of `fakes`, each value `{e}`.
fn writes(a: Allocator, d: Design, dev: u16, first: u32, end: u32) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (d.param[first..end], d.value[first..end], first..) |p, v, w| {
        try out.print(a, "{s}{s}:{e}", .{ if (w > first) " " else "", fakes[dev].keys[@backingInt(p)], v });
    }
    return out.items;
}

/// Checks that rows `first..end` of `d` are `want`, each key by its name
/// on row `dev` of `fakes`, each value to 1e-15 relative.
fn expectWrites(d: Design, dev: u16, first: u32, end: u32, want: []const Write) !void {
    try testing.expectEqual(want.len, end - first);
    for (d.param[first..end], d.value[first..end], want) |p, v, w| {
        try testing.expectEqualStrings(w[0], fakes[dev].keys[@backingInt(p)]);
        try testing.expectApproxEqRel(w[1], v, 1e-15);
    }
}

/// The writes of model `id` of `d` (`writes`).
fn modelWrites(a: Allocator, d: Design, id: u32) ![]const u8 {
    const m = d.models[id];
    return writes(a, d, @backingInt(m.device), m.writes.start, m.writes.start + m.writes.len);
}

/// The batch of `d` whose device is row `dev`.
fn batchOf(d: Design, dev: u16) core.design.Batch {
    for (d.batches) |b| {
        if (@backingInt(b.device) == dev) return b;
    }
    unreachable; // a test asks only for a device its deck has
}

/// Instance `k`'s writes of the batch of row `dev` (`writes`).
fn instanceWrites(a: Allocator, d: Design, dev: u16, k: u32) ![]const u8 {
    const b = batchOf(d, dev);
    return writes(a, d, dev, b.first[k], b.first[k + 1]);
}

/// Each model id of the batch of row `dev`, `.none` as `rows.none`.
fn column(a: Allocator, d: Design, dev: u16) ![]const u32 {
    const b = batchOf(d, dev);
    const out = try a.alloc(u32, b.count());
    for (b.model, out) |m, *o| o.* = @backingInt(m);
    return out;
}

/// Elaborates `local_deck` up to the expansion with the variant memo's
/// context `C`, and checks two models named `dl`, `is` 1e-14 and 1e-15,
/// on the column {0, 1, 0}.
fn expectLocal(comptime C: type) !void {
    var g = try read(local_deck);
    defer g.deinit();
    const a = g.arena.allocator();
    var d = try declare.declare(a, &g.deck);
    try testing.expectEqual(0, d.diags.len);
    const t = try template.compile(a, &g.deck, &d, &fakes);
    try testing.expectEqual(0, t.diags.items.len);
    const x = try expand.expandWith(1, C, a, &g.deck, &d, &t, &fakes);
    try testing.expectEqual(0, x.diags.len);
    try testing.expectEqual(2, x.design.models.len);
    for (x.design.models) |m| try testing.expectEqualStrings("dl", g.deck.names.str(m.name));
    try testing.expectEqualStrings("is:1e-14", try modelWrites(a, x.design, 0));
    try testing.expectEqualStrings("is:1e-15", try modelWrites(a, x.design, 1));
    try testing.expectEqualSlices(u32, &.{ 0, 1, 0 }, try column(a, x.design, fdiode));
}

test "a .model row writes its type and keys in order" {
    // Oracle: the guide (`type=pnp` is the second word of a BJT's pair)
    // and binder.zig:129 (the second word writes -1 into the polarity
    // parameter), by hand. Q1 leaves its substrate out: gummel_poon
    // requires three pins.
    var g = try read(
        \\R0 (n0 0) resistor r=1
        \\.model q gummel_poon type=pnp is=2e-15 bf=50
        \\Q1 (c b e) q
        \\
    );
    defer g.deinit();
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    const d = e.design;
    try testing.expectEqual(1, d.models.len);
    try testing.expectEqualStrings("q", g.deck.names.str(d.models[0].name));
    try testing.expectEqualStrings("type:-1e0 is:2e-15 bf:5e1", try modelWrites(a, d, 0));
    try testing.expectEqualSlices(u32, &.{0}, try column(a, d, fbjt));
    const b = batchOf(d, fbjt);
    try testing.expectEqual(.none, b.pins[3]);
    for (b.pins[0..3], [_][]const u8{ "c", "b", "e" }) |pin, name| try testing.expectEqualStrings(name, g.deck.names.str(d.node_names[@backingInt(pin)]));
}

test "type, level and family codes; numeric type passes on a family with no polarity" {
    // Oracle: lang/model.zig:95-126 (a missing `type` is `missing_key`,
    // a word not of the pair `unknown_family` with the value, `level=`
    // `retired`), the guide's family table (mosvar's `type` and `typep`
    // are numbers; `ltra` is documented, so "not yet") and diode.va:83
    // (the diode declares `level`), by hand, one deck per row.
    const head = "R0 (n0 0) resistor r=1\n";
    const rows_ = [_]struct { []const u8, []const u8, Want }{
        .{ ".model q gummel_poon is=1\n", "Q1 (c b e) q\n", .{ .code = .missing_key, .at = ".model q", .arg = "type" } },
        .{ ".model q gummel_poon type=n\n", "Q1 (c b e) q\n", .{ .code = .unknown_family, .at = ".model q", .arg = "n" } },
        .{ ".model q gummel_poon type=-1\n", "Q1 (c b e) q\n", .{ .code = .unknown_family, .at = ".model q", .arg = "-1" } },
        .{ ".model d diode type=n\n", "D1 (a 0) d\n", .{ .code = .unknown_parameter, .at = ".model d", .arg = "type" } },
        .{ ".model q gummel_poon type=npn level=1\n", "Q1 (c b e) q\n", .{ .code = .retired, .at = ".model q", .arg = "level" } },
        .{ ".model x nosuch\n", "X1 (a b) x\n", .{ .code = .unknown_family, .at = ".model x", .arg = "nosuch" } },
        .{ ".model lt ltra r=0.1\n", "T1 (a 0 b 0) lt\n", .{ .code = .not_expressible, .at = ".model lt", .arg = "ltra" } },
    };
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (rows_) |row| try expectProblems(try std.mem.concat(arena.allocator(), u8, &.{ head, row[0], row[1] }), &.{row[2]});
    const passes = [_]struct { []const u8, u16, []const u8 }{
        .{ ".model d diode level=3\nD1 (a 0) d\n", fdiode, "level:3e0" },
        .{ ".model v mosvar type=-1 typep=1\nY1 (a b 0) v\n", fvar, "type:-1e0 typep:1e0" },
    };
    for (passes) |row| {
        var g = try read(try std.mem.concat(arena.allocator(), u8, &.{ head, row[0] }));
        defer g.deinit();
        const a = g.arena.allocator();
        const e = try elab.elaborate(a, &g.deck, &fakes);
        try testing.expectEqual(0, e.diags.len);
        try testing.expectEqual(row[1], @backingInt(e.design.models[0].device));
        try testing.expectEqualStrings(row[2], try modelWrites(a, e.design, 0));
    }
}

test "an unused model is never reported or made" {
    // Oracle: the legacy `boundCard` (a card is checked when a device
    // first binds it), `read_by_builder` (net_cards.zig:86-89: `vgs_max`
    // binds on no card) and lead decision 9, by hand: `q` (no `type`)
    // and `z` (no family) stand unused; `d`'s SOA limit is not written.
    var g = try read(
        \\R0 (n0 0) resistor r=1
        \\.model q gummel_poon is=1
        \\.model z nosuch
        \\.model d diode is=1e-14 vgs_max=5
        \\D1 (a 0) d
        \\
    );
    defer g.deinit();
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqual(1, e.design.models.len);
    try testing.expectEqualStrings("is:1e-14", try modelWrites(a, e.design, 0));
}

test "an instance's m is the multiplier, never a grading or a knee" {
    // Oracle: net_devices.zig:203-208 (`to_mfactor`: a card whose own
    // `m` is its card's writes `mfactor`) and the guide ("`m=` is m
    // parallel copies"), by hand: the diode's `m` is its grading, the
    // HFET's its knee, the BJT's its multiplier.
    var g = try read(
        \\R0 (n0 0) resistor r=1
        \\.model d diode is=1e-14
        \\.model h hfet1 type=n
        \\.model q gummel_poon type=npn
        \\D1 (a 0) d m=2
        \\N1 (a b 0) h m=3
        \\Q1 (a b 0) q m=4
        \\
    );
    defer g.deinit();
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqualStrings("mfactor:2e0", try instanceWrites(a, e.design, fdiode, 0));
    try testing.expectEqualStrings("mfactor:3e0", try instanceWrites(a, e.design, fhfet, 0));
    try testing.expectEqualStrings("m:4e0", try instanceWrites(a, e.design, fbjt, 0));
}

test "a modelled device takes the product above it" {
    // Oracle: README decision 9 (every modelled device takes the
    // product of the `m` of the subcircuit instances above it), by
    // hand: X1's `m=3` is each device's multiplier, appended after its
    // own writes.
    var g = try read(
        \\R0 (n0 0) resistor r=1
        \\.model d diode is=1e-14
        \\.model q gummel_poon type=npn
        \\.model n mos1 type=n
        \\.subckt cell (a) {
        \\    D1 (a 0) d
        \\    Q1 (a a 0) q
        \\    M1 (a a 0 0) n w=1 l=2
        \\}
        \\X1 (p) cell m=3
        \\
    );
    defer g.deinit();
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqualStrings("mfactor:3e0", try instanceWrites(a, e.design, fdiode, 0));
    try testing.expectEqualStrings("m:3e0", try instanceWrites(a, e.design, fbjt, 0));
    try testing.expectEqualStrings("w:1e0 l:2e0 m:3e0", try instanceWrites(a, e.design, fmos, 0));
}

test "the multiplier on a .model is refused; a diode's grading m is written" {
    // Oracle: lead decision 3 (a `.model`'s multiplier is refused: the
    // BJT's `m`), and the diode's `m` is its grading, a key of its own,
    // by hand.
    try expectProblems(
        \\R0 (n0 0) resistor r=1
        \\.model q gummel_poon type=npn m=2
        \\Q1 (c b e) q
        \\
    , &.{.{ .code = .unknown_parameter, .at = ".model q", .arg = "m" }});
    var g = try read(
        \\R0 (n0 0) resistor r=1
        \\.model d diode m=0.4
        \\D1 (a 0) d
        \\
    );
    defer g.deinit();
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqualStrings("m:4e-1", try modelWrites(a, e.design, 0));
}

test "a bin bound the device declares is written to it, as the legacy binds it" {
    // Oracle: the legacy binder, by hand: net_cards.zig:86-89's
    // `read_by_builder` only silences a key the device leaves unbound,
    // so bsim4va.va:748-763's `lmax` is bound (lead decision 9, amended).
    var g = try read(
        \\R0 (n0 0) resistor r=1
        \\.model n bsim4 type=n lmax=2u u0=0.04
        \\M1 (d g 0 0) n l=1u w=1u
        \\
    );
    defer g.deinit();
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqualStrings("type:1e0 lmax:2e-6 u0:4e-2", try modelWrites(a, e.design, 0));
}

test "a bin bound or SOA limit the device does not declare is never written" {
    // Oracle: as above: models/mos1.va declares no bound and no SOA
    // limit, so the legacy binds none and warns of none; by hand.
    var g = try read(
        \\R0 (n0 0) resistor r=1
        \\.model n mos1 type=n lmin=0 lmax=2u wmin=0 wmax=10u vds_max=5 kp=1e-4
        \\M1 (d g 0 0) n l=1u w=1u
        \\
    );
    defer g.deinit();
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqualStrings("type:1e0 kp:1e-4", try modelWrites(a, e.design, 0));
}

test "a local model is one variant per distinct value set" {
    // Oracle: reader_models.zig `localRow` and `readModel` (one card per
    // distinct value set, named as the `.model`), by hand.
    try expectLocal(variants.Ctx);
}

test "a hash collision never merges two variants" {
    // Oracle: as above, with every variant hashed to 0: only `eql`
    // tells them apart.
    const Collide = struct {
        x: *const expand.Expander,
        pub fn hash(_: @This(), _: variants.Variant) u64 {
            return 0;
        }
        pub fn eql(c: @This(), a: variants.Variant, b: variants.Variant) bool {
            return variants.Ctx.eql(.{ .x = c.x }, a, b);
        }
    };
    try expectLocal(Collide);
}

test "elaborating models frees everything when an allocation fails" {
    // Oracle: std.testing.checkAllAllocationFailures and `FailOnce`
    // over a deck with a top-level model, a local model in two variants
    // and two bins.
    const S = struct {
        fn run(gpa: Allocator, src: []const u8) !void {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            var deck = try esp.parse(arena.allocator(), testing.io, .{ .path = "deck.esp", .bytes = src });
            try testing.expectEqual(0, deck.diags.items.len);
            const e = try elab.elaborate(arena.allocator(), &deck, &fakes);
            try testing.expectEqual(0, e.diags.len);
            try testing.expectEqual(5, e.design.models.len);
        }
    };
    const src = local_deck ++
        \\.model q gummel_poon type=npn is=1e-15
        \\Q1 (c b e) q
        \\.model nch.1 mos1 type=n lmin=0 lmax=1u wmin=0 wmax=10u
        \\.model nch.2 mos1 type=n lmin=1u lmax=10u wmin=0 wmax=10u
        \\M1 (d g 0 0) nch w=1u l=0.5u
        \\M2 (d g 0 0) nch w=1u l=2u
        \\
    ;
    try testing.checkAllAllocationFailures(testing.allocator, S.run, .{src});
    // The arena above meets few of `elaborate`'s allocations, and a
    // failing allocator fails every one after the first, which hides a
    // swallowed failure. So each allocation alone fails in turn, over
    // the arena: a run that met it must return it, never finish.
    var i: usize = 0;
    // Bound: one run per allocation `elaborate` makes, then one more.
    while (true) : (i += 1) {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var deck = try esp.parse(arena.allocator(), testing.io, .{ .path = "deck.esp", .bytes = src });
        var once: FailOnce = .{ .child = arena.allocator(), .fail = i };
        const e = elab.elaborate(once.allocator(), &deck, &fakes);
        if (once.n > i) try testing.expectError(error.OutOfMemory, e) else break;
    }
}

test "a bin is chosen by l and w, with the legacy's slack, the last declared winning" {
    // Oracle: netlist_view.zig:296-298 (`binHolds`: inside the bounds,
    // or within 1e-9 of one) and reader_finish.zig:131-137 (the last
    // declared bin that holds), by hand: M1's l is inside nch.1 only;
    // M2's 1u is a bound of both, and nch.2 is declared last; M3's l is
    // 0.5n past nch.2's lmax. No bound is written. M4, 2n past it, is
    // held by none.
    var g = try read(bins ++
        \\M1 (d g 0 0) nch w=1u l=0.5u
        \\M2 (d g 0 0) nch w=1u l=1u
        \\M3 (d g 0 0) nch w=1u l=10.0005u
        \\
    );
    defer g.deinit();
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 1 }, try column(a, e.design, fmos));
    try testing.expectEqual(2, e.design.models.len);
    try testing.expectEqualStrings("nch.1", g.deck.names.str(e.design.models[0].name));
    try testing.expectEqualStrings("nch.2", g.deck.names.str(e.design.models[1].name));
    try testing.expectEqualStrings("type:1e0 kp:1e-4", try modelWrites(a, e.design, 0));
    try testing.expectEqualStrings("type:1e0 kp:2e-4", try modelWrites(a, e.design, 1));
    try expectProblems(bins ++ "M4 (d g 0 0) nch w=1u l=10.002u\n", &.{.{ .code = .bin_not_found, .at = "M4", .arg = "nch" }});
}

test "scale scales the geometry; the bins see the scaled values" {
    // Oracle: reader_finish.zig:94-118, by hand: `l w` times 1e-6, `ad
    // as` times 1e-12; with wnflag the bin reads W = 12e-6 / 2 = 6e-6,
    // inside nch.1; without it 12e-6 is past every wmax. The model's
    // bounds are written as the card gives them, unscaled.
    const m1 = "M1 (d g 0 0) nch l=0.5 w=12 nf=2 ad=4 as=4\n";
    var g = try read(".option scale=1e-6 wnflag=1\n" ++ bins4 ++ m1);
    defer g.deinit();
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    const b = batchOf(e.design, fbsim4);
    const geo = [_]Write{ .{ "l", 5e-7 }, .{ "w", 1.2e-5 }, .{ "nf", 2 }, .{ "ad", 4e-12 }, .{ "as", 4e-12 } };
    try expectWrites(e.design, fbsim4, b.first[0], b.first[1], &geo);
    try testing.expectEqualStrings("nch.1", g.deck.names.str(e.design.models[0].name));
    const card = [_]Write{ .{ "type", 1 }, .{ "lmin", 0 }, .{ "lmax", 1e-6 }, .{ "wmin", 0 }, .{ "wmax", 1e-5 }, .{ "u0", 0.04 } };
    const w = e.design.models[0].writes;
    try expectWrites(e.design, fbsim4, w.start, w.start + w.len, &card);
    try expectProblems(".option scale=1e-6\n" ++ bins4 ++ m1, &.{.{ .code = .bin_not_found, .at = "M1", .arg = "nch" }});
}

test "local bins fall through to the global model; a non-MOS x.N is no bin" {
    // Oracle: reader_models.zig:128-160 (`picked orelse
    // model_ids.get(name)`; a bin is an M card's), by hand: no local bin
    // holds l = 5u, so M1 takes the top-level nch; `d.1` is a diode, so
    // it is reached by its own name and needs no bounds.
    var g = try read(
        \\R0 (n0 0) resistor r=1
        \\.model nch mos1 type=n kp=3e-4
        \\.subckt cell (a) {
        \\    .model nch.1 mos1 type=n lmin=0 lmax=1u wmin=0 wmax=10u
        \\    M1 (a a 0 0) nch l=5u w=1u
        \\}
        \\X1 (p) cell
        \\.model d.1 diode is=1e-14
        \\D1 (a 0) d.1
        \\
    );
    defer g.deinit();
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    const m = e.design.models[@backingInt(batchOf(e.design, fmos).model[0])];
    try testing.expectEqualStrings("nch", g.deck.names.str(m.name));
    try testing.expectEqualStrings("is:1e-14", try modelWrites(a, e.design, @backingInt(batchOf(e.design, fdiode).model[0])));
}

test "a binned instance without l, with a live l, or a bin missing a bound" {
    // Oracle: section 2.3 of the spec and lead decisions 5 and 7, by
    // hand: no `l` holds no bin; a swept `l` cannot pick one before the
    // sweeps are read; a bin without `wmax` is refused at its `.model`.
    try expectProblems(bins ++ "M1 (d g 0 0) nch w=1u\n", &.{.{ .code = .bin_not_found, .at = "M1", .arg = "nch" }});
    try expectProblems(
        \\R0 (n0 0) resistor r=1
        \\.model nch.2 mos1 type=n lmin=1u lmax=10u wmin=0
        \\M1 (d g 0 0) nch w=1u l=2u
        \\
    , &.{.{ .code = .missing_key, .at = ".model nch.2", .arg = "wmax" }});
    const src = ".param lx=1u\n" ++ bins ++ "M1 (d g 0 0) nch w=1u l=lx\n";
    var g = try read(src);
    defer g.deinit();
    const a = g.arena.allocator();
    var d = try declare.declare(a, &g.deck);
    try testing.expectEqual(0, d.diags.len);
    d.scope.live[g.deck.names.find("lx").?.index()] = 0;
    const t = try template.compile(a, &g.deck, &d, &fakes);
    try testing.expectEqual(1, t.diags.items.len);
    try testing.expectEqual(.not_expressible, t.diags.items[0].code);
    try testing.expectEqual(std.mem.find(u8, src, "M1").?, t.diags.items[0].at);
    try testing.expectEqualStrings("l", g.deck.names.str(@fromBackingInt(t.diags.items[0].arg)));
}

test "a bins set across two families is wrong_kind" {
    // Oracle: section 2.2 "Checks" of the spec (every candidate of one
    // name is on one device row), by hand: nch.1 is a mos1, nch.2 a
    // BSIM4.
    try expectProblems(
        \\R0 (n0 0) resistor r=1
        \\.model nch.1 mos1 type=n lmin=0 lmax=1u wmin=0 wmax=10u
        \\.model nch.2 bsim4 type=n lmin=1u lmax=10u wmin=0 wmax=10u
        \\M1 (d g 0 0) nch w=1u l=2u
        \\
    , &.{.{ .code = .wrong_kind, .at = "M1", .arg = "nch" }});
}
