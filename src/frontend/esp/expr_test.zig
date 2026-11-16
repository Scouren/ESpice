//! Tests of the ESPice reader's expressions. Oracles: postfix sequences
//! written by hand from the precedence and associativity rules of
//! docs/using/language.md "Expressions"; the mode rules of the same
//! section ("In a behavioural source only") as `core.expr.facts` tables
//! them; `core.expr.depth` as a certificate that every tape is well formed;
//! the size of the tape as a count derived by hand (a chain of n `**` is
//! 2n + 1 ops); codes pinned, never message text.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const lexer = @import("lexer.zig");
const number = @import("number.zig");
const expr = @import("expr.zig");
const Code = core.diag.Code;

/// The tables one test reads into, and what `read` returned.
const Got = struct {
    arena: std.heap.ArenaAllocator,
    names: core.InternPool = .{},
    tape: core.expr.Tape = .{},
    nums: std.MultiArrayList(expr.Num) = .empty,
    exprs: std.ArrayList(core.expr.Span) = .empty,
    problems: std.ArrayList(expr.Problem) = .empty,
    val: ?expr.Val = null,
    /// The text of the token the cursor stopped on.
    rest: []const u8 = "",

    fn deinit(g: *Got) void {
        g.arena.deinit();
    }

    /// The value as text: `num:<value>:<unit>`, `name:<name>`, or the
    /// postfix ops separated by blanks: a constant as its value, a name as
    /// itself, a probe with its operands, a variadic call as `code/count`,
    /// a user call as `name!/count`, any other op as its code's name.
    fn text(g: *Got) ![]const u8 {
        const a = g.arena.allocator();
        const v = g.val orelse return "syntax";
        var out: std.ArrayList(u8) = .empty;
        switch (v.tag) {
            .num => {
                const n = g.nums.get(v.ix);
                try out.print(a, "num:{d}:{s}", .{ n.value, if (n.unit) |u| @tagName(u) else "-" });
            },
            .name => try out.print(a, "name:{s}", .{g.names.str(@fromBackingInt(v.ix))}),
            .expr => {
                const ops = g.tape.slice(g.exprs.items[v.ix]);
                // Certificate: the tape leaves exactly one value.
                if (core.expr.depth(ops) == null) return "malformed";
                for (ops, 0..) |op, i| {
                    if (i > 0) try out.append(a, ' ');
                    switch (op.code) {
                        .num => try out.print(a, "{d}", .{g.tape.consts.items[op.a]}),
                        .param => try out.appendSlice(a, g.names.str(@fromBackingInt(op.a))),
                        .v, .op => if (op.b == core.expr.none)
                            try out.print(a, "{t}({s})", .{ op.code, g.names.str(@fromBackingInt(op.a)) })
                        else
                            try out.print(a, "{t}({s},{s})", .{ op.code, g.names.str(@fromBackingInt(op.a)), g.names.str(@fromBackingInt(op.b)) }),
                        .i => try out.print(a, "i({s})", .{g.names.str(@fromBackingInt(op.a))}),
                        .ucall => try out.print(a, "{s}!/{d}", .{ g.names.str(@fromBackingInt(op.a)), op.b }),
                        else => if (core.expr.facts.get(op.code).shape == .variadic)
                            try out.print(a, "{t}/{d}", .{ op.code, op.b })
                        else
                            try out.print(a, "{t}", .{op.code}),
                    }
                }
            },
            .none, .call => try out.appendSlice(a, "?"),
        }
        return out.items;
    }
};

// ---- private ----

/// Reads one expression from the start of `src` in `mode`.
fn read(src: []const u8, mode: expr.Mode) !Got {
    var g: Got = .{ .arena = .init(testing.allocator) };
    errdefer g.deinit();
    const a = g.arena.allocator();
    var lexed = try lexer.lex(a, src);
    var c: lexer.Cursor = .init(src, lexed.tokens.slice());
    const out: expr.Out = .{ .gpa = a, .names = &g.names, .tape = &g.tape, .nums = &g.nums, .exprs = &g.exprs, .problems = &g.problems };
    g.val = expr.read(&c, out, mode) catch |err| switch (err) {
        error.Syntax => null,
        error.OutOfMemory => return err,
    };
    g.rest = try a.dupe(u8, c.text());
    // The stage reports the codes it lists and no other.
    for (g.problems.items) |p| try testing.expect(std.mem.findScalar(Code, &expr.codes, p.code) != null);
    return g;
}

fn expectPostfix(src: []const u8, want: []const u8) !void {
    var g = try read(src, .behavioural);
    defer g.deinit();
    try testing.expectEqualStrings(want, try g.text());
    try testing.expectEqual(0, g.problems.items.len);
}

fn expectProblem(src: []const u8, mode: expr.Mode, code: Code, at: u32) !void {
    var g = try read(src, mode);
    defer g.deinit();
    errdefer std.debug.print("{s}: {any}\n", .{ src, g.problems.items });
    try testing.expectEqual(1, g.problems.items.len);
    try testing.expectEqual(code, g.problems.items[0].code);
    try testing.expectEqual(at, g.problems.items[0].at);
}

test "precedence and associativity" {
    // Oracle: language.md "Expressions", by hand: `?:` loosest and to the
    // right, then `||`, `&&`, `== !=`, `< <= > >=`, `+ -`, `* /` (each to
    // the left), a sign or `!`, then `**` to the right, which binds
    // tighter than a sign on its left and takes one on its right.
    try expectPostfix("1 + 2 * 3", "1 2 3 mul add");
    try expectPostfix("a - b - c", "a b sub c sub");
    try expectPostfix("a / b * c", "a b div c mul");
    try expectPostfix("a ** b ** c", "a b c pow_real pow_real");
    try expectPostfix("-a ** 2", "a 2 pow_real neg");
    try expectPostfix("a ** -b", "a b neg pow_real");
    try expectPostfix("2 * -a", "2 a neg mul");
    try expectPostfix("x - -1", "x 1 neg sub");
    try expectPostfix("a < b == c", "a b lt c eq");
    try expectPostfix("a == b < c", "a b c lt eq");
    try expectPostfix("a <= b != c >= d", "a b le c d ge ne");
    try expectPostfix("a || b && c", "a b c land lor");
    try expectPostfix("a > b && c || d", "a b gt c land d lor");
    try expectPostfix("!a == b", "a not b eq");
    try expectPostfix("a + b ? c : d", "a b add c d select");
    try expectPostfix("c ? x : y ? z : w", "c x y z w select select");
    try expectPostfix("(a + b) * c", "a b add c mul");
    try expectPostfix("+a + b", "a b add");
}

test "a lone literal and a lone name leave no op on the tape" {
    // Oracle: language.md "Types": a literal keeps its unit, "a number
    // with or without its unit"; a literal is signs and a number
    // (regression: `nharm=-1.5` and `.param v = -1.8V`, study defect 15).
    // Values by the number rules: 1.8, 5 * 1e-2, 150 * 1e-9.
    const rows = [_]struct { []const u8, []const u8 }{
        .{ "1.8V", "num:1.8:V" },
        .{ "-1.8V", "num:-1.8:V" },
        .{ "- -2", "num:2:-" },
        .{ "+5%", "num:0.05:pct" },
        .{ "-1.5", "num:-1.5:-" },
        .{ "vdd", "name:vdd" },
        .{ "+vdd", "name:vdd" },
    };
    for (rows) |row| {
        var g = try read(row[0], .value);
        defer g.deinit();
        try testing.expectEqualStrings(row[1], try g.text());
        try testing.expectEqual(0, g.tape.ops.items.len);
        try testing.expectEqual(0, g.tape.consts.items.len);
        try testing.expectEqual(0, g.exprs.items.len);
    }
    // Anything computed is an expression.
    var g = try read("-vdd", .value);
    defer g.deinit();
    try testing.expectEqualStrings("vdd neg", try g.text());
    var h = try read("2 * 1.8V", .value);
    defer h.deinit();
    try testing.expectEqualStrings("2 1.8 mul", try h.text());
}

test "names ignore case; function names do not" {
    // Oracle: language.md "Files and statements", Case: names ignore case;
    // functions are written in lower case (so `SQRT(` is a user function).
    var g = try read("VDD + vdd + Vdd", .value);
    defer g.deinit();
    try testing.expectEqualStrings("vdd vdd add vdd add", try g.text());
    try testing.expectEqual(g.tape.ops.items[0].a, g.tape.ops.items[1].a);
    var h = try read("SQRT(x) + sqrt(x)", .value);
    defer h.deinit();
    try testing.expectEqualStrings("x sqrt!/1 x sqrt add", try h.text());
}

test "calls: commas between arguments, one code per function, its count" {
    // Oracle: language.md "Expressions" (the function list: `log` is the
    // natural logarithm, `pow` the real power, `pwr` the signed one) and
    // decision G3 (commas are required); `mod(a, b)` replaces `%` (decision
    // G5). A function is one tape code; only `pwl` and a user function
    // carry their argument count.
    try expectPostfix("sqrt(a*a + b*b)", "a a mul b b mul add sqrt");
    try expectPostfix("max(a, b) / 2", "a b max 2 div");
    try expectPostfix("mod(7, 4)", "7 4 mod");
    try expectPostfix("idiv(7, 4)", "7 4 idiv");
    try expectPostfix("pow(x, 0.5)", "x 0.5 pow_real");
    try expectPostfix("pwr(x, 0.5)", "x 0.5 pow_sgn");
    try expectPostfix("log(x) - ln(x)", "x ln x ln sub");
    try expectPostfix("par(2, 2)", "2 2 par!/2");
    try expectPostfix("agauss(0, 1, 3)", "0 1 3 agauss");
    try expectPostfix("pwl(v(a), 0, 0, 1, 2)", "v(a) 0 0 1 2 pwl/5");
    try expectProblem("sqrt(a, b)", .value, .arity, 0);
    try expectProblem("1 + sqrt()", .value, .arity, 4);
    try expectProblem("pwl(v(a), 0, 0, 1)", .behavioural, .arity, 0);
    try expectProblem("max(a b)", .value, .unexpected, 6);
    try expectProblem("max(a, k=1)", .value, .wrong_kind, 8);
}

test "what an expression may read, by mode" {
    // Oracle: language.md "Expressions": `v(n)`, `v(a,b)`, `i(name)`,
    // `time`, `hertz` and `u uramp u2 eq0 ne0 gt0 lt0 ge0 le0 pwl ddt` in a
    // behavioural source only; decision: `temper` anywhere a value stands;
    // `op(instance, variable)` in a measured signal only.
    try expectPostfix("v(a) * v(b, c) + i(Vs)", "v(a) v(b,c) mul i(vs) add");
    try expectPostfix("v(ctl) > 0.5 ? 1m : 0", "v(ctl) 0.5 gt 0.001 0 select");
    try expectPostfix("u(time - 1) * ddt(v(x))", "time 1 sub u v(x) ddt mul");
    try expectPostfix("v(\"net<3>\", 0)", "v(net<3>,0)");
    try expectProblem("2 * v(a)", .value, .reads_circuit, 4);
    try expectProblem("time", .value, .reads_circuit, 0);
    try expectProblem("1 + hertz", .signal, .reads_circuit, 4);
    try expectProblem("ddt(x)", .value, .reads_circuit, 0);
    try expectProblem("v(a) + 1", .meas_value, .meas_signal, 0);
    try expectProblem("op(M1, gm)", .behavioural, .reads_circuit, 0);
    var g = try read("r0 * (1 + tc * (temper - 27))", .value);
    defer g.deinit();
    try testing.expectEqual(0, g.problems.items.len);
    try testing.expect(core.expr.reads(g.tape.slice(g.exprs.items[0])).temper);
    try testing.expect(!core.expr.reads(g.tape.slice(g.exprs.items[0])).circuit);
    var s = try read("v(out) * i(Vdd) + op(x1.m1, gm)", .signal);
    defer s.deinit();
    try testing.expectEqual(0, s.problems.items.len);
    try testing.expectEqualStrings("v(out) i(vdd) mul op(x1.m1,gm) add", try s.text());
    try testing.expect(core.expr.reads(s.tape.slice(s.exprs.items[0])).circuit);
}

test "an expression ends where the next token cannot continue it" {
    // Oracle: language.md "Expressions": "It may contain blanks; it ends
    // where the next token cannot continue it. Parentheses group, and
    // carry an expression over lines."
    const rows = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "1k tc1=2", "num:1000:-", "tc1" },
        .{ "vdd/2 l=1um", "vdd 2 div", "l" },
        .{ "a -b c", "a b sub", "c" },
        .{ "a\n+ b", "name:a", "\n" },
        .{ "(a\n+ b) c", "a b add", "c" },
        .{ "a, b", "name:a", "," },
        .{ "a) b", "name:a", ")" },
        .{ "f(a,\n b) x", "a b f!/2", "x" },
    };
    for (rows) |row| {
        var g = try read(row[0], .value);
        defer g.deinit();
        try testing.expectEqualStrings(row[1], try g.text());
        try testing.expectEqualStrings(row[2], g.rest);
    }
}

test "a chain of ** grows the tape linearly" {
    // Oracle: by hand, `x**1**1...` with n exponents is the name, n
    // constants and n `pow` ops: 2n + 1. Regression: the text printer wrote
    // the exponent four times per level (study defect 2: 4^n bytes, out of
    // memory at n = 12).
    for ([_]usize{ 2, 12, 16, 200 }) |n| {
        var src: std.ArrayList(u8) = .empty;
        defer src.deinit(testing.allocator);
        try src.append(testing.allocator, 'x');
        for (0..n) |_| try src.appendSlice(testing.allocator, "**1");
        var g = try read(src.items, .behavioural);
        defer g.deinit();
        try testing.expectEqual(0, g.problems.items.len);
        try testing.expectEqual(2 * n + 1, g.tape.ops.items.len);
        try testing.expectEqual(core.expr.Code.param, g.tape.ops.items[0].code);
        try testing.expectEqual(core.expr.Code.pow_real, g.tape.ops.items[2 * n].code);
    }
}

test "nesting past the cap is a row, never a stack overflow" {
    // Oracle: the named cap, expr.depth_max = 256: 10,000 levels of each
    // nesting form give `too_deep`; 100 levels read.
    const deep = 10_000;
    const forms = [_]struct { []const u8, []const u8 }{ .{ "(", "1" }, .{ "-", "x" }, .{ "f(", "1" }, .{ "1**", "1" } };
    for (forms) |form| {
        var src: std.ArrayList(u8) = .empty;
        defer src.deinit(testing.allocator);
        for (0..deep) |_| try src.appendSlice(testing.allocator, form[0]);
        try src.appendSlice(testing.allocator, form[1]);
        var g = try read(src.items, .value);
        defer g.deinit();
        try testing.expect(g.val == null);
        try testing.expectEqual(1, g.problems.items.len);
        try testing.expectEqual(Code.too_deep, g.problems.items[0].code);
    }
    var nested: std.ArrayList(u8) = .empty;
    defer nested.deinit(testing.allocator);
    for (0..100) |_| try nested.append(testing.allocator, '(');
    try nested.append(testing.allocator, '1');
    for (0..100) |_| try nested.append(testing.allocator, ')');
    var ok = try read(nested.items, .value);
    defer ok.deinit();
    try testing.expectEqualStrings("num:1:-", try ok.text());
    try testing.expect(expr.depth_max == 256);
}

test "every problem is a row with its place" {
    // Oracle: by hand; the offsets are the byte of the offending token.
    try expectProblem("1 +", .value, .unexpected, 3);
    try expectProblem("(1 + 2", .value, .unclosed, 6);
    try expectProblem("(1 2)", .value, .unexpected, 3);
    try expectProblem("a ? b", .value, .unexpected, 5);
    try expectProblem("* 2", .value, .unexpected, 0);
    try expectProblem("v()", .behavioural, .unexpected, 2);
    try expectProblem("op(M1)", .signal, .unexpected, 5);
    // A number that does not read is a row, and the expression goes on.
    var g = try read("1M + 2 * 10meg", .value);
    defer g.deinit();
    try testing.expectEqual(2, g.problems.items.len);
    try testing.expectEqual(Code.bare_mega, g.problems.items[0].code);
    try testing.expectEqual(0, g.problems.items[0].at);
    try testing.expectEqual(Code.spice_suffix, g.problems.items[1].code);
    try testing.expectEqual(9, g.problems.items[1].at);
    try testing.expect(g.val != null);
    // `1F` warns and reads.
    var f = try read("1F", .value);
    defer f.deinit();
    try testing.expectEqual(Code.farad_warning, f.problems.items[0].code);
    try testing.expectEqualStrings("num:1:F", try f.text());
}

test "the same text gives the same rows, and an allocation failure leaks nothing" {
    // Oracle: determinism (two runs compare equal) and
    // std.testing.checkAllAllocationFailures.
    const src = "sqrt(a*a + v(x, y)**2) > lim ? -1.5 : f(a, 2.2k)";
    var g = try read(src, .behavioural);
    defer g.deinit();
    var h = try read(src, .behavioural);
    defer h.deinit();
    try testing.expectEqualStrings(try g.text(), try h.text());
    try testing.expectEqualStrings("a a mul v(x,y) 2 pow_real add sqrt lim gt 1.5 neg a 2200 f!/2 select", try g.text());
    const S = struct {
        fn run(gpa: std.mem.Allocator, text: []const u8) !void {
            var names: core.InternPool = .{};
            defer names.deinit(gpa);
            var tape: core.expr.Tape = .{};
            defer tape.deinit(gpa);
            var nums: std.MultiArrayList(expr.Num) = .empty;
            defer nums.deinit(gpa);
            var exprs: std.ArrayList(core.expr.Span) = .empty;
            defer exprs.deinit(gpa);
            var problems: std.ArrayList(expr.Problem) = .empty;
            defer problems.deinit(gpa);
            var lexed = try lexer.lex(gpa, text);
            defer lexed.deinit(gpa);
            var c: lexer.Cursor = .init(text, lexed.tokens.slice());
            _ = expr.read(&c, .{ .gpa = gpa, .names = &names, .tape = &tape, .nums = &nums, .exprs = &exprs, .problems = &problems }, .behavioural) catch |err| switch (err) {
                error.Syntax => {},
                error.OutOfMemory => return err,
            };
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, S.run, .{src});
    try testing.checkAllAllocationFailures(testing.allocator, S.run, .{"1 + ( 2"});
    _ = number;
}

test "lower-casing in blocks is the scalar lower-casing, for every byte, place and length" {
    // Oracle: `std.ascii.lowerString`, the scalar form `expr.lower`
    // replaced (ASCII letters only; every other byte, the ones above 127
    // included, as written). Differential, three ways: every byte value
    // at every place of a name of 1 to 17 bytes (the one-store path and
    // its edge); every length from 0 to 64 with an upper-case letter at
    // every place (the blocks of 16 and the last block that overlaps);
    // seeded random bytes of every length up to `lower_max`, each read
    // from a slice of exactly its length, so a read past the name is an
    // index out of bounds.
    var got: [expr.lower_max]u8 = undefined;
    var want: [expr.lower_max]u8 = undefined;
    var text: [expr.lower_max]u8 = undefined;
    for (1..18) |n| {
        for (0..n) |place| {
            for (0..256) |byte| {
                @memset(text[0..n], 'q');
                text[place] = @intCast(byte);
                try testing.expectEqualSlices(u8, std.ascii.lowerString(&want, text[0..n]), expr.lower(&got, text[0..n]));
            }
        }
    }
    for (0..65) |n| {
        for (0..n + 1) |place| {
            @memset(text[0..n], 'x');
            if (place < n) text[place] = 'A' + @as(u8, @intCast(place % 26));
            try testing.expectEqualSlices(u8, std.ascii.lowerString(&want, text[0..n]), expr.lower(&got, text[0..n]));
        }
    }
    var prng: std.Random.DefaultPrng = .init(0x6c6f776572);
    const random = prng.random();
    for (0..20_000) |_| {
        const n = random.uintAtMost(usize, expr.lower_max);
        const name = try testing.allocator.alloc(u8, n);
        defer testing.allocator.free(name);
        random.bytes(name);
        // Half the names are letters only, as names are.
        if (random.boolean()) for (name) |*c| {
            c.* = "ABCxyzMNOpqr019_.$"[c.* % 18];
        };
        try testing.expectEqualSlices(u8, std.ascii.lowerString(&want, name), expr.lower(&got, name));
    }
    // `intern` is `lower`, then the pool: one name however it is cased.
    // The postfix of `a + b + c + d` is `a b add c add d add`: the names
    // are ops 0, 1, 3 and 5.
    var g = try read("VeryLongInstanceName_0123456789 + verylonginstancename_0123456789 + Ab + aB", .value);
    defer g.deinit();
    try testing.expectEqualStrings("verylonginstancename_0123456789 verylonginstancename_0123456789 add ab add ab add", try g.text());
    try testing.expectEqual(g.tape.ops.items[0].a, g.tape.ops.items[1].a);
    try testing.expectEqual(g.tape.ops.items[3].a, g.tape.ops.items[5].a);
}
