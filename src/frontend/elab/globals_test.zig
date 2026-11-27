//! Tests of the elaborator's global scope, `globals.Scope`, over decks
//! read by the reader's `parse`, and of what `declare` does with it: the
//! two walks, the conditions, the options. Oracles: docs/using/language.md
//! "Parameters and functions" and its examples, each value worked out by
//! hand in the test's comment; the titles of the codes in core/diag.zig;
//! named caps (`globals.depth_max`, `globals.ops_max`), both sides; the
//! twins `expressions` and `step_param` of tests/lang/examples, their
//! values by exact arithmetic; a recorded measurement of ngspice-45
//! (src/frontend/tests/netlist.zig:716-721). A tolerance of 1e-15 is the reader's own
//! accuracy for a literal with a decimal fraction (its mantissa times ten
//! to a power, esp/number.zig); whole-number results are compared exactly.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const rows = @import("../esp/rows.zig");
const esp = @import("../esp/root.zig");
const read = @import("../esp/testing.zig").read;
const globals = @import("globals.zig");
const declare = @import("declare.zig");
const words = @import("testing.zig").words;
const Scope = globals.Scope;

// ---- private ----

/// The scope of every `.param` and `.func` statement of `deck`, in file
/// order, each name of `swept` a swept parameter (rows 0, 1, ...), every
/// `.param` statement settled. `refused` gets one `code:name` line per
/// statement that has a name with no value.
fn settled(a: std.mem.Allocator, deck: *const rows.Deck, swept: []const []const u8, refused: *std.ArrayList(u8)) !Scope {
    const func = try a.alloc(u32, deck.names.offs.items.len -| 1);
    @memset(func, rows.none);
    var s = try Scope.init(a, deck, func);
    for (deck.stmts.items(.kind), 0..) |kind, i| {
        if (kind == rows.Kind.of(.func)) func[deck.row(.func, @intCast(i)).def.name.index()] = @intCast(i);
        if (kind == rows.Kind.of(.param)) s.define(@intCast(i), .outside);
    }
    for (swept, 0..) |name, row| s.live[deck.names.find(name).?.index()] = @intCast(row);
    for (deck.stmts.items(.kind), 0..) |kind, i| {
        if (kind != rows.Kind.of(.param)) continue;
        if (try s.settle(@intCast(i))) continue;
        try refused.print(a, "{t}:{s}\n", .{ s.refusal.code, if (s.refusal.arg == 0) "" else deck.names.str(@fromBackingInt(s.refusal.arg)) });
    }
    return s;
}

fn valueOf(s: *const Scope, name: []const u8) f64 {
    return s.values[s.deck.names.find(name).?.index()];
}

fn stateOf(s: *const Scope, name: []const u8) globals.State {
    return s.state[s.deck.names.find(name).?.index()];
}

/// The kept tape of `name` as words (`testing.zig`).
fn tapeOf(a: std.mem.Allocator, s: *const Scope, name: []const u8) ![]const u8 {
    return words(a, s, s.tape[s.deck.names.find(name).?.index()]);
}

/// The names of the instances `d.order` keeps, in order.
fn instances(a: std.mem.Allocator, deck: *const rows.Deck, d: declare.Declared) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (d.order) |s| {
        if (deck.stmts.items(.kind)[s] != .instance) continue;
        if (out.items.len > 0) try out.append(a, ' ');
        try out.appendSlice(a, deck.names.str(deck.instances.items(.name)[deck.stmts.items(.row)[s]]));
    }
    return out.items;
}

/// The problems as `code@offset:name`, one per line; the name is the
/// row's `arg`, empty for 0.
fn problems(a: std.mem.Allocator, deck: *const rows.Deck, diags: []const core.Diag) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (diags) |x| try out.print(a, "{t}@{d}:{s}\n", .{ x.code, x.at, if (x.arg == 0) "" else deck.names.str(@fromBackingInt(x.arg)) });
    return out.items;
}

test "the guide's `.param` and `.func` examples have their values" {
    // Oracle: language.md:483-485, by hand. vdd is 1.8 and tr 20e-12
    // (prefix p, language.md:98-100); half = vdd/2 = 0.9; par(a, b) =
    // a*b/(a + b), so par(3, 6) = 18/9 = 2 exactly and par(vdd, vdd) =
    // vdd/2 = 0.9. An optimized parameter (language.md:832, :845) stands
    // at its initial value until an optimizer moves it: wn = 1um = 1e-6.
    var g = try read(
        \\.param vdd = 1.8V  tr = 20ps
        \\.param half = vdd/2
        \\.func  par(a, b) = a*b/(a + b)
        \\.param rp = par(3, 6)  rs = par(vdd, vdd)
        \\.param wn = optimize(opt1, 1um, lo=0.5um, hi=5um)
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    var refused: std.ArrayList(u8) = .empty;
    const s = try settled(a, &g.deck, &.{}, &refused);
    try testing.expectEqualStrings("", refused.items);
    try testing.expectApproxEqRel(@as(f64, 1.8), valueOf(&s, "vdd"), 1e-15);
    try testing.expectApproxEqRel(@as(f64, 20e-12), valueOf(&s, "tr"), 1e-15);
    try testing.expectApproxEqRel(@as(f64, 0.9), valueOf(&s, "half"), 1e-15);
    try testing.expectEqual(2, valueOf(&s, "rp"));
    try testing.expectApproxEqRel(@as(f64, 0.9), valueOf(&s, "rs"), 1e-15);
    try testing.expectApproxEqRel(@as(f64, 1e-6), valueOf(&s, "wn"), 1e-15);
    for ([_][]const u8{ "vdd", "tr", "half", "rp", "rs" }) |name| try testing.expectEqual(globals.State.number, stateOf(&s, name));
}

test "a name stands for its last definition, wherever it is read" {
    // Oracle: language.md:490 ("When the top level defines a name twice,
    // the later one wins"), by hand: b is 2 for every reader, the one
    // above its first definition and the one between the two: a = 2 + 1
    // = 3, c = 2 * 10 = 20. A reversed chain reads through names defined
    // below it: q0 = 1 and each q(k) = q(k-1) + 1, so q9 = 10.
    var g = try read(
        \\.param a = b + 1
        \\.param b = 1
        \\.param c = b * 10
        \\.param b = 2
        \\.param q9 = q8 + 1  q8 = q7 + 1  q7 = q6 + 1  q6 = q5 + 1  q5 = q4 + 1
        \\.param q4 = q3 + 1  q3 = q2 + 1  q2 = q1 + 1  q1 = q0 + 1  q0 = 1
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    var refused: std.ArrayList(u8) = .empty;
    const s = try settled(a, &g.deck, &.{}, &refused);
    try testing.expectEqualStrings("", refused.items);
    try testing.expectEqual(2, valueOf(&s, "b"));
    try testing.expectEqual(3, valueOf(&s, "a"));
    try testing.expectEqual(20, valueOf(&s, "c"));
    try testing.expectEqual(10, valueOf(&s, "q9"));
}

test "a chain of parameters longer than the nesting cap settles in statement order" {
    // Oracle: by hand: p0 = 1 and p(k) = p(k-1) + 1, so p199 = 200. Each
    // is settled where it stands and reads a number, so 200 links nest
    // one level, not 200 (the old reader's #110, reader_params.zig:45-48).
    try testing.expect(200 > globals.depth_max);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, ".param p0 = 1\n");
    for (1..200) |k| try text.print(testing.allocator, ".param p{d} = p{d} + 1\n", .{ k, k - 1 });
    var g = try read(text.items);
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    var refused: std.ArrayList(u8) = .empty;
    const s = try settled(a, &g.deck, &.{}, &refused);
    try testing.expectEqualStrings("", refused.items);
    try testing.expectEqual(200, valueOf(&s, "p199"));
}

test "a function is spliced where it is called" {
    // Oracle: language.md:491 ("A function is expanded where it is
    // called") and :144 (a name directly followed by `(` is a call), by
    // hand: sq(x) = x*x, q(x) = sq(sq(x)), so q(3) = 81; hyp(3, 4) =
    // sqrt(9 + 16) = 5; a parameter and a function may share a name:
    // sq + sq(2) = 7 + 4 = 11.
    var g = try read(
        \\.func sq(x) = x*x
        \\.func q(x) = sq(sq(x))
        \\.func hyp(a, b) = sqrt(sq(a) + sq(b))
        \\.param y = q(3)  h = hyp(3, 4)
        \\.param sq = 7
        \\.param z = sq + sq(2)
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    var refused: std.ArrayList(u8) = .empty;
    const s = try settled(a, &g.deck, &.{}, &refused);
    try testing.expectEqualStrings("", refused.items);
    try testing.expectEqual(81, valueOf(&s, "y"));
    try testing.expectEqual(5, valueOf(&s, "h"));
    try testing.expectEqual(11, valueOf(&s, "z"));
}

test "what has no value is refused with its code and its name" {
    // Oracle: the codes' titles (core/diag.zig): 5004 "a name nothing
    // defines" (:164), 5006 "a parameter defined through itself" (:166),
    // 5008 "a function nothing defines" (:168), 3009 "the wrong number of
    // arguments" (:143), 2004 "nested deeper than the reader reads"
    // (:131) for a function that calls itself, 3010 "reads the circuit
    // outside a behavioural source" (:144). One line per statement, the
    // name the code is about; a refused name stays unsettled, and the
    // statement after it still settles.
    var g = try read(
        \\.param a = nosuch + 1
        \\.param p = q  q = p
        \\.param f1 = nofunc(1)
        \\.func two(x, y) = x + y
        \\.param f2 = two(1)
        \\.func loop(x) = loop(x)
        \\.param f3 = loop(1)
        \\.func probe(x) = x * v(n1)
        \\.param f4 = probe(2)
        \\.param ok = 4
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    var refused: std.ArrayList(u8) = .empty;
    const s = try settled(a, &g.deck, &.{}, &refused);
    try testing.expectEqualStrings("undefined_name:nosuch\ncyclic_parameter:p\nunknown_function:nofunc\narity:two\ntoo_deep:\nreads_circuit:\n", refused.items);
    for ([_][]const u8{ "a", "p", "q", "f1", "f2", "f3", "f4" }) |name| try testing.expectEqual(globals.State.unseen, stateOf(&s, name));
    try testing.expectEqual(4, valueOf(&s, "ok"));
    try testing.expectEqual(globals.State.number, stateOf(&s, "ok"));
}

test "a name an `.if` arm defines is barred, and a barred name stays barred" {
    // Oracle: by hand, on the scope alone. Statement 0 defines v; statement
    // 1, taken as an arm's, bars v and w; statement 0 defined again does
    // not lift the bar; f is barred in the function column. So d = v + 1
    // and c = f(1) are `conditional_name` (code 5017, "a condition reads a
    // name an .if arm defines") with the barred name, and e = 3, which
    // reads neither, is 3. The statements, counted by hand: 0 and 1 the two
    // `.param v`, 2 `.func f`, 3 d, 4 c, 5 e.
    var g = try read(
        \\.param v = 1
        \\.param v = 2  w = 3
        \\.func f(x) = x
        \\.param d = v + 1
        \\.param c = f(1)
        \\.param e = 3
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const func = try a.alloc(u32, g.deck.names.offs.items.len - 1);
    @memset(func, rows.none);
    func[g.deck.names.find("f").?.index()] = globals.barred;
    var s = try Scope.init(a, &g.deck, func);
    s.define(0, .outside);
    s.define(1, .arm);
    s.define(0, .outside);
    for ([_]u32{ 3, 4, 5 }) |stmt| s.define(stmt, .outside);
    try testing.expect(!try s.settle(3));
    try testing.expectEqual(core.diag.Code.conditional_name, s.refusal.code);
    try testing.expectEqualStrings("v", g.deck.names.str(@fromBackingInt(s.refusal.arg)));
    try testing.expect(!try s.settle(4));
    try testing.expectEqual(core.diag.Code.conditional_name, s.refusal.code);
    try testing.expectEqualStrings("f", g.deck.names.str(@fromBackingInt(s.refusal.arg)));
    try testing.expect(try s.settle(5));
    try testing.expectEqual(3, valueOf(&s, "e"));
}

test "a value that reads a swept name, `temper` or a distribution keeps its tape" {
    // Oracle: by hand, with `rval` marked as swept parameter 0. rval's own
    // definition is the number 1000. half = rval/2 reads it, so it keeps
    // the rows `live0 2 div`; k = half + 1 keeps half's rows and its own;
    // sq(rval) puts the argument where each x stood: `live0 live0 mul`.
    // t2 reads `temper`; g draws, and its value is the call's first
    // argument (language.md:860: each returns nom). n and m read
    // neither: numbers, no tape.
    var g = try read(
        \\.param rval = 1k
        \\.param half = rval/2  t2 = 2*temper  g = agauss(1k, 30, 3)
        \\.param k = half + 1  n = 3  m = n*2
        \\.func sq(x) = x*x
        \\.param s2 = sq(rval)
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    var refused: std.ArrayList(u8) = .empty;
    const s = try settled(a, &g.deck, &.{"rval"}, &refused);
    try testing.expectEqualStrings("", refused.items);
    try testing.expectEqual(globals.State.number, stateOf(&s, "rval"));
    try testing.expectEqual(1000, valueOf(&s, "rval"));
    try testing.expectEqualStrings("live0 2 div", try tapeOf(a, &s, "half"));
    try testing.expectEqualStrings("live0 2 div 1 add", try tapeOf(a, &s, "k"));
    try testing.expectEqualStrings("live0 live0 mul", try tapeOf(a, &s, "s2"));
    try testing.expectEqualStrings("2 temper mul", try tapeOf(a, &s, "t2"));
    try testing.expectEqualStrings("1000 30 3 agauss", try tapeOf(a, &s, "g"));
    for ([_][]const u8{ "half", "k", "s2", "t2", "g" }) |name| try testing.expectEqual(globals.State.kept, stateOf(&s, name));
    try testing.expectEqual(1000, valueOf(&s, "g"));
    try testing.expect(std.math.isNan(valueOf(&s, "half")));
    try testing.expect(std.math.isNan(valueOf(&s, "t2")));
    try testing.expectEqual(globals.State.number, stateOf(&s, "m"));
    try testing.expectEqual(6, valueOf(&s, "m"));
    try testing.expectEqualStrings("", try tapeOf(a, &s, "m"));
}

test "one value expands to at most `ops_max` rows" {
    // Oracle: the named cap, both sides. f1(x) = x + x and f(k)(x) =
    // f(k-1)(x) + f(k-1)(x): f(k)(1) is 2^k and expands to 2^(k+1) - 1
    // rows (3 for k = 1, then twice the rows and one more). f19(1) is
    // 2^20 - 1 rows, inside the cap of 2^20: its value is 2^19 = 524288.
    // f20(1) is 2^21 - 1 rows: `too_deep`.
    try testing.expectEqual(1 << 20, globals.ops_max);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, ".func f1(x) = x + x\n");
    for (2..21) |k| try text.print(testing.allocator, ".func f{d}(x) = f{d}(x) + f{d}(x)\n", .{ k, k - 1, k - 1 });
    try text.appendSlice(testing.allocator, ".param y19 = f19(1)\n.param y20 = f20(1)\n");
    var g = try read(text.items);
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    var refused: std.ArrayList(u8) = .empty;
    const s = try settled(a, &g.deck, &.{}, &refused);
    try testing.expectEqualStrings("too_deep:\n", refused.items);
    try testing.expectEqual(524288, valueOf(&s, "y19"));
    try testing.expectEqual(globals.State.unseen, stateOf(&s, "y20"));
}

test "the docs twins `expressions` and `step_param`: the values of their parameters" {
    // Oracle: the twins' text and exact arithmetic. expressions.esp:
    // f0 = 1kHz = 1000; c = 10nF = 1e-8; r = 1/(2*3.14159265*f0*c) =
    // 1/(6.2831853e-5) = 15915.494327375638595... (the fraction
    // 1e12/62831853, worked with exact rationals). step_param.esp:
    // rval = 1k = 1000, the nominal run's value; marked as swept
    // parameter 0, its own definition is still that number.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var refused: std.ArrayList(u8) = .empty;
    const expressions = try esp.parse(a, testing.io, .{ .path = "tests/lang/examples/expressions.esp" });
    try testing.expectEqual(0, expressions.diags.items.len);
    const e = try settled(a, &expressions, &.{}, &refused);
    try testing.expectEqual(1000, valueOf(&e, "f0"));
    try testing.expectApproxEqRel(@as(f64, 1e-8), valueOf(&e, "c"), 1e-15);
    try testing.expectApproxEqRel(@as(f64, 15915.494327375639), valueOf(&e, "r"), 1e-12);
    const step_param = try esp.parse(a, testing.io, .{ .path = "tests/lang/examples/step_param.esp" });
    try testing.expectEqual(0, step_param.diags.items.len);
    const p = try settled(a, &step_param, &.{"rval"}, &refused);
    try testing.expectEqual(1000, valueOf(&p, "rval"));
    try testing.expectEqual(globals.State.number, stateOf(&p, "rval"));
    try testing.expectEqualStrings("", refused.items);
}

test "a condition reads the parameters outside every `.if` chain, wherever they stand" {
    // Oracle: a recorded measurement of ngspice-45, the decks re-spelled
    // (src/frontend/tests/netlist.zig:716-721, `ngspice -n -b`): with
    // `a=1` above an `.if (a==1)` and `a=2` below it, the `.else` arm is
    // the one read; a parameter defined only below the `.if` that reads
    // it is read. So `sel` is 2 at its `.if` (R2, not R1), and `late`,
    // defined below, is 2 at its (R3).
    var g = try read(
        \\R0 (a 0) resistor r=1
        \\.param sel = 1
        \\.if sel == 1 { R1 (a 0) resistor r=1 }
        \\.else { R2 (a 0) resistor r=1 }
        \\.param sel = 2
        \\.if late == 2 { R3 (a 0) resistor r=1 }
        \\.param late = 2
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const d = try declare.declare(a, &g.deck);
    try testing.expectEqualStrings("r0 r2 r3", try instances(a, &g.deck, d));
    try testing.expectEqualStrings("", try problems(a, &g.deck, d.diags));
    try testing.expectEqual(2, valueOf(&d.scope, "sel"));
}

test "a parameter of a kept arm is global; a condition does not read it" {
    // Oracle: language.md:502-504 and :490, by hand, and the rule of
    // this section: a condition reads only what stands outside every
    // `.if` chain (ngspice's manual, section 2.15, allows no `.param`
    // inside an `.if`: tests/conformance/tests/netlist/syntax/
    // ngspice_expressions.sp:20). corner is 1, so w = 2 is kept and
    // w = 3 is not: x = w * 10 = 20. `never` stands in an arm that is
    // not kept: nothing defines it, so y is `undefined_name` at its
    // statement. The last `.if` reads w, which arms define:
    // `conditional_name` there, and R1 is not kept. The walk's row comes
    // first, then the parameters' in statement order.
    const src =
        \\R0 (a 0) resistor r=1
        \\.param corner = 1
        \\.if corner == 1 { .param w = 2 }
        \\.else { .param w = 3 }
        \\.if 0 { .param never = 1 }
        \\.param x = w * 10
        \\.param y = never + 1
        \\.if w == 2 { R1 (a 0) resistor r=1 }
        \\
    ;
    var g = try read(src);
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const d = try declare.declare(a, &g.deck);
    try testing.expectEqualStrings("r0", try instances(a, &g.deck, d));
    try testing.expectEqual(2, valueOf(&d.scope, "w"));
    try testing.expectEqual(20, valueOf(&d.scope, "x"));
    try testing.expectEqual(globals.State.unseen, stateOf(&d.scope, "y"));
    const want = try std.fmt.allocPrint(a, "conditional_name@{d}:w\nundefined_name@{d}:never\n", .{ std.mem.find(u8, src, ".if w == 2").?, std.mem.find(u8, src, ".param y").? });
    try testing.expectEqualStrings(want, try problems(a, &g.deck, d.diags));
}

test "an option reads the global scope: a parameter and a function defined below it" {
    // Oracle: language.md:490 and "Options", by hand: rt = 2e-4 and
    // tc = 85 are read by the `.option` above them; n2(60) = 2*60 = 120.
    var g = try read(
        \\.option reltol=rt temp=tc itl1=n2(60)
        \\.func n2(x) = 2*x
        \\.param rt = 2e-4  tc = 85
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const d = try declare.declare(a, &g.deck);
    try testing.expectEqualStrings("", try problems(a, &g.deck, d.diags));
    try testing.expectEqual(2e-4, d.options.defaults.tol.reltol);
    try testing.expectEqual(85, d.options.defaults.temp_c.?);
    try testing.expectEqual(120, d.options.defaults.tol.itl1);
}

test "an allocation failure while the scope settles is OutOfMemory, with nothing leaked" {
    // Oracle: std.testing.checkAllAllocationFailures over a deck that
    // takes every path: a condition over a parameter, a call inside a
    // call, a kept tape read by another, an option over the scope, a row.
    const S = struct {
        fn run(gpa: std.mem.Allocator, src: []const u8) !void {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const deck = try esp.parse(arena.allocator(), testing.io, .{ .path = "deck.esp", .bytes = src });
            try testing.expectEqual(0, deck.diags.items.len);
            const d = try declare.declare(arena.allocator(), &deck);
            try testing.expectEqual(1, d.diags.len);
        }
    };
    const src =
        \\.func sq(x) = x*x
        \\.func q(x) = sq(sq(x))
        \\.param n = q(2)  t2 = 2*temper  sum = t2 + n
        \\.if n == 16 { .param w = 1 }
        \\.option reltol=1/n
        \\.param bad = nosuch
        \\
    ;
    try testing.checkAllAllocationFailures(testing.allocator, S.run, .{src});
}

test "a condition that reads a name an `.if` arm defines is refused" {
    // Oracle: the rule (section 2, rule 5 of the E2 spec; ngspice's manual
    // allows no `.param` in an `.if`), by hand. The arm is not kept, and
    // still it defines v and twice: so no condition may read them. The
    // row is `conditional_name` (5017) at the condition, with the name:
    // v for `.if v == 1`; v again for `.if t == 2`, since t = v + 1
    // reads it; twice for the call. `free` is defined in no arm: its
    // condition holds and R4 is kept. For every other reader the arm
    // changes nothing: v = 1 and t = 2.
    const src =
        \\R0 (a 0) resistor r=1
        \\.param v = 1  t = v + 1
        \\.func twice(x) = 2*x
        \\.if 0 {
        \\    .param v = 2
        \\    .func twice(x) = 3*x
        \\}
        \\.if v == 1 { R1 (a 0) resistor r=1 }
        \\.if t == 2 { R2 (a 0) resistor r=1 }
        \\.if twice(1) == 2 { R3 (a 0) resistor r=1 }
        \\.param free = 5
        \\.if free == 5 { R4 (a 0) resistor r=1 }
        \\
    ;
    var g = try read(src);
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const d = try declare.declare(a, &g.deck);
    try testing.expectEqualStrings("r0 r4", try instances(a, &g.deck, d));
    const want = try std.fmt.allocPrint(a, "conditional_name@{d}:v\nconditional_name@{d}:v\nconditional_name@{d}:twice\n", .{ std.mem.find(u8, src, ".if v == 1").?, std.mem.find(u8, src, ".if t == 2").?, std.mem.find(u8, src, ".if twice(1)").? });
    try testing.expectEqualStrings(want, try problems(a, &g.deck, d.diags));
    try testing.expectEqual(1, valueOf(&d.scope, "v"));
    try testing.expectEqual(2, valueOf(&d.scope, "t"));
}

test "a value over a subcircuit's own parameters: a name is its slot first, then the scope's" {
    // Oracle: language.md:488-489 ("A name is looked up in its own
    // subcircuit first, then at the top level") and :491 (a function is
    // expanded where it is called, and its body is the top level's), by
    // hand. `a` and `b` are own, slots 0 and 1; the top level has g = 3
    // and a = 5. Then a*b + g is `slot0 slot1 mul 3 add`: the own `a`,
    // not the global 5. scaled(b) = b*a puts the argument where x stood
    // and reads the body's `a` at the top level: `slot1 5 mul`. g*2 reads
    // no slot: the number 6 and no tape. A value that reads a slot has
    // no number. With no own parameter, a*b + g reads the top level,
    // where nothing defines b.
    var g = try read(
        \\.param g = 3  a = 5
        \\.func scaled(x) = x*a
        \\R1 (n 0) resistor r=a*b + g
        \\R2 (n 0) resistor r=scaled(b)
        \\R3 (n 0) resistor r=g*2
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    var refused: std.ArrayList(u8) = .empty;
    var s = try settled(a, &g.deck, &.{}, &refused);
    try testing.expectEqualStrings("", refused.items);
    const slots = try a.alloc(u32, s.def.len);
    @memset(slots, rows.none);
    slots[g.deck.names.find("a").?.index()] = 0;
    slots[g.deck.names.find("b").?.index()] = 1;
    const r1 = (try s.value(g.deck.settings(.resistor, 0).r.v, slots)).?;
    try testing.expectEqualStrings("slot0 slot1 mul 3 add", try words(a, &s, r1.tape));
    try testing.expect(std.math.isNan(r1.number));
    const r2 = (try s.value(g.deck.settings(.resistor, 1).r.v, slots)).?;
    try testing.expectEqualStrings("slot1 5 mul", try words(a, &s, r2.tape));
    const r3 = (try s.value(g.deck.settings(.resistor, 2).r.v, slots)).?;
    try testing.expectEqual(6, r3.number);
    try testing.expectEqual(0, r3.tape.len);
    try testing.expectEqual(null, try s.value(g.deck.settings(.resistor, 0).r.v, &.{}));
    try testing.expectEqual(core.diag.Code.undefined_name, s.refusal.code);
    try testing.expectEqualStrings("b", g.deck.names.str(@fromBackingInt(s.refusal.arg)));
    try testing.expectEqual(6, (try s.number(g.deck.settings(.resistor, 2).r.v)).?);
}
