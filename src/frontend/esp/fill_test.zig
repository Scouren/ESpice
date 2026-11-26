//! Tests of the generic statement filler. Oracles: language.md "Files
//! and statements" (`directive = "." word subject... setting...`,
//! `setting = key "=" value | flag`) and "What is checked, and when"
//! (an unknown, a missing and a repeated key are each reported, and the
//! file goes on); the rule rows' definitions in schema.zig `RuleKind`,
//! applied by hand to each case; codes pinned, never message text. The
//! slot reader here is a fake that takes one token per value (its
//! `problem`, `slot`, `open` and `push` are what the filler calls), so
//! only the filler is under test.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const lexer = @import("lexer.zig");
const schema = @import("schema.zig");
const calls = @import("schema_calls.zig");
const meas = @import("schema_meas.zig");
const runs = @import("schema_runs.zig");
const fill_ = @import("fill.zig");
const Cursor = lexer.Cursor;
const Code = core.diag.Code;
const Error = fill_.Error;

/// A slot reader that takes one token per value and stores the token's
/// row where the schema stores a value, so a test can ask for its text.
const Fake = struct {
    gpa: std.mem.Allocator,
    problems: std.ArrayList(fill_.Problem) = .empty,
    /// The key texts of the open settings read, each followed by `;`.
    opened: std.ArrayList(u8) = .empty,

    fn deinit(f: *Fake) void {
        f.problems.deinit(f.gpa);
        f.opened.deinit(f.gpa);
    }

    pub fn problem(f: *Fake, p: fill_.Problem) std.mem.Allocator.Error!void {
        // The stage reports the codes it lists and no other.
        std.debug.assert(std.mem.findScalar(Code, &fill_.codes, p.code) != null);
        try f.problems.append(f.gpa, p);
    }

    pub fn slot(f: *Fake, comptime T: type, c: *Cursor) Error!T {
        if (@typeInfo(T) == .@"enum") {
            const v = std.meta.stringToEnum(T, c.text()) orelse return f.fail(c);
            c.advance();
            return v;
        }
        switch (comptime std.meta.activeTag(T.slot)) {
            .value => {
                // One token, and a call's arguments when it is `name(`.
                const call = c.peek() == .word and c.glued() and c.peekNext() == .l_paren;
                const v = f.token(c);
                if (call) f.group(c);
                return .{ .v = v };
            },
            .string => {
                if (c.peek() != .string) return f.fail(c);
                const at = c.at();
                const len: u32 = @intCast(c.text().len);
                c.advance();
                return .{ .at = at + 1, .len = len - 2 };
            },
            .name, .node, .ref => return .{ .n = @fromBackingInt(f.token(c)) },
            .probe => {
                const first = f.token(c);
                f.group(c);
                return .{ .f = .v, .a = first, .b = schema.none };
            },
            .range => {
                const id = c.pos;
                if (c.peek() == .word) c.advance();
                f.group(c);
                return .{ .id = id };
            },
            .list, .tuple, .group, .many => {
                const start = c.pos;
                f.group(c);
                return .{ .start = start, .len = 0 };
            },
            .pair => {
                f.group(c);
                return undefined;
            },
            .either => {
                const A = T.A;
                const admits = if (@typeInfo(A) == .@"enum")
                    c.peek() == .word and std.meta.stringToEnum(A, c.text()) != null
                else if (A.slot == .calls)
                    c.peek() == .word and c.glued() and c.peekNext() == .l_paren
                else
                    false;
                return if (admits) .{ .a = try f.slot(A, c) } else .{ .b = try f.slot(T.B, c) };
            },
            .calls => {
                const Tag = std.meta.Tag(T);
                const tag = std.meta.stringToEnum(Tag, c.text()) orelse return f.fail(c);
                c.advance();
                if (!c.eat(.l_paren)) return f.fail(c);
                c.nest += 1;
                inline for (@typeInfo(T).@"union".field_names, @typeInfo(T).@"union".field_types) |name, M| {
                    if (std.mem.eql(u8, name, @tagName(tag))) {
                        const args = try fill_.fill(M, f, c, .paren);
                        if (!c.eat(.r_paren)) return f.fail(c);
                        c.nest -= 1;
                        return @unionInit(T, name, args);
                    }
                }
                unreachable;
            },
            .open, .func_def => return f.fail(c),
        }
    }

    pub fn open(f: *Fake, comptime O: type, c: *Cursor, into: *O) Error!void {
        // The key: a word, or a probe such as `v(out)`.
        try f.opened.appendSlice(f.gpa, c.text());
        try f.opened.append(f.gpa, ';');
        c.advance();
        f.group(c);
        if (!c.eat(.equal)) return f.fail(c);
        _ = try f.slot(O.Val, c);
        into.len += 1;
    }

    pub fn push(f: *Fake, comptime M: type, c: *Cursor, into: *M) Error!void {
        _ = try f.slot(M.Elem, c);
        into.len += 1;
    }

    /// Steps over one token and returns its row.
    fn token(f: *Fake, c: *Cursor) u32 {
        _ = f;
        const row = c.pos;
        c.advance();
        return row;
    }

    /// Steps over a bracketed group, if one starts here.
    fn group(f: *Fake, c: *Cursor) void {
        _ = f;
        const open_tag = c.peek();
        if (open_tag != .l_paren and open_tag != .l_bracket) return;
        var depth: u32 = 0;
        while (true) {
            const t = c.tags[c.pos];
            if (t == .eof) return;
            if (t == .l_paren or t == .l_bracket) depth += 1;
            if (t == .r_paren or t == .r_bracket) depth -= 1;
            c.advance();
            if (depth == 0) return;
        }
    }

    fn fail(f: *Fake, c: *Cursor) Error {
        try f.problem(.{ .code = .unexpected, .field = fill_.Problem.no_field, .at = c.at() });
        return error.Syntax;
    }
};

const Tran = schema.SpecOf(.tran);

// ---- private ----

/// One statement filled by the fake: the row (null after `Syntax`), the
/// problems, and the text of the token the cursor stopped on.
fn Got(comptime S: type) type {
    return struct {
        row: ?S,
        fake: Fake,
        lexed: lexer.Lexed,
        src: []const u8,
        rest: []const u8,

        fn deinit(g: *@This()) void {
            g.fake.deinit();
            g.lexed.deinit(testing.allocator);
        }

        /// The text of the token a value slot took.
        fn text(g: *const @This(), v: u32) []const u8 {
            return lexer.text(g.src, g.lexed.tokens.items(.tag)[v], g.lexed.tokens.items(.start)[v]);
        }

        /// The problems as `code:field-name` separated by blanks.
        fn problems(g: *const @This(), buf: []u8) []const u8 {
            var w: std.Io.Writer = .fixed(buf);
            for (g.fake.problems.items, 0..) |p, i| {
                if (i > 0) w.writeByte(' ') catch unreachable;
                const name = if (p.field == fill_.Problem.no_field) "-" else fill_.Info(S).names[p.field];
                w.print("{t}:{s}", .{ p.code, name }) catch unreachable;
            }
            return w.buffered();
        }
    };
}

/// Fills `S` from `src` (the items after the directive's name, or a
/// call's arguments after its `(` when `end` is `.paren`).
fn read(comptime S: type, src: []const u8, end: fill_.End) !Got(S) {
    var lexed = try lexer.lex(testing.allocator, src);
    errdefer lexed.deinit(testing.allocator);
    var c: Cursor = .init(src, lexed.tokens.slice());
    if (end == .paren) c.nest = 1;
    var fake: Fake = .{ .gpa = testing.allocator };
    errdefer fake.deinit();
    const row: ?S = fill_.fill(S, &fake, &c, end) catch |err| switch (err) {
        error.Syntax => null,
        error.OutOfMemory => return err,
    };
    return .{ .row = row, .fake = fake, .lexed = lexed, .src = src, .rest = c.text() };
}

fn expectProblems(comptime S: type, src: []const u8, want: []const u8) !void {
    var g = try read(S, src, .line);
    defer g.deinit();
    var buf: [512]u8 = undefined;
    try testing.expectEqualStrings(want, g.problems(&buf));
}

test "keys fill their fields in any order; an absent optional is null, an absent flag false" {
    // Oracle: language.md "Transient": `.tran stop= step= [start=]
    // [maxstep=] [uic]`; "Files and statements": settings in any order.
    var g = try read(Tran, "step=1ns stop=10us uic\n", .line);
    defer g.deinit();
    const row = g.row.?;
    try testing.expectEqualStrings("10us", g.text(row.stop.v));
    try testing.expectEqualStrings("1ns", g.text(row.step.v));
    try testing.expect(row.start == null);
    try testing.expect(row.maxstep == null);
    try testing.expect(row.uic);
    try testing.expect(row.sweep == null);
    try testing.expectEqual(0, g.fake.problems.items.len);
    try testing.expectEqualStrings("\n", g.rest);
    var h = try read(Tran, "stop=1 step=2 start=3 maxstep=4", .line);
    defer h.deinit();
    try testing.expectEqualStrings("3", h.text(h.row.?.start.?.v));
    try testing.expectEqualStrings("4", h.text(h.row.?.maxstep.?.v));
    try testing.expect(!h.row.?.uic);
}

test "an unknown key is a row and the keys after it are still read" {
    // Oracle: language.md "What is checked, and when": "every problem in
    // it is reported, not only the first: an unknown directive, key ...".
    var g = try read(Tran, "stop=1 bogus=a+b step=2 nope=[1, 2] uic\n", .line);
    defer g.deinit();
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("unknown_key:- unknown_key:-", g.problems(&buf));
    // The rows are at the two keys: bytes 7 and 24.
    try testing.expectEqual(7, g.fake.problems.items[0].at);
    try testing.expectEqual(24, g.fake.problems.items[1].at);
    try testing.expectEqualStrings("2", g.text(g.row.?.step.v));
    try testing.expect(g.row.?.uic);
}

test "a missing, a repeated and a valued flag key" {
    // Oracle: the same sentence: "a missing or repeated key"; language.md
    // "Types": a flag is "the bare key".
    try expectProblems(Tran, "stop=1\n", "missing_key:step");
    try expectProblems(Tran, "uic\n", "missing_key:stop missing_key:step");
    try expectProblems(Tran, "stop=1 step=2 stop=3\n", "repeated_key:stop");
    try expectProblems(Tran, "stop=1 step=2 uic uic\n", "repeated_key:uic");
    try expectProblems(Tran, "stop=1 step=2 uic=1\n", "wrong_kind:uic");
    try expectProblems(Tran, "stop=1 step=2 7\n", "arity:-");
    // A missing required key gives no row.
    var g = try read(Tran, "stop=1\n", .line);
    defer g.deinit();
    try testing.expect(g.row == null);
    // The row is at the statement's first item.
    try testing.expectEqual(0, g.fake.problems.items[0].at);
}

test "positional subjects fill in order; a Many takes the rest" {
    // Oracle: language.md "Structure": `.connect a b`, `.global n1 n2
    // ...`; "Files": `.lib "file" section`; "Models": `.model name family
    // setting...`. `.connect a b` also shows that a subject may be
    // spelled like a key.
    var g = try read(schema.SpecOf(.connect), "a b\n", .line);
    defer g.deinit();
    try testing.expectEqual(0, g.fake.problems.items.len);
    try testing.expectEqual(0, g.row.?.a.n.index());
    try testing.expectEqual(1, g.row.?.b.n.index());
    var gl = try read(schema.SpecOf(.global), "vdd vss vbb\n", .line);
    defer gl.deinit();
    try testing.expectEqual(3, gl.row.?.nodes.len);
    var lib = try read(schema.SpecOf(.lib), "\"pdk.lib\" tt\n", .line);
    defer lib.deinit();
    try testing.expectEqual(1, lib.row.?.file.at);
    try testing.expectEqual(7, lib.row.?.file.len);
    try expectProblems(schema.SpecOf(.connect), "a\n", "missing_key:b");
    try expectProblems(schema.SpecOf(.connect), "a b c\n", "arity:-");
    try expectProblems(schema.SpecOf(.global), "\n", "missing_key:nodes");
    // A subject given by position and again by its key is a repeat.
    try expectProblems(schema.SpecOf(.lib), "\"f\" tt section=ss\n", "repeated_key:section");
}

test "settings no field names go to the open field, within its counts" {
    // Oracle: language.md "Parameters and functions" (`.param a = 1 b =
    // 2`), "Models" (model settings), "Initial conditions" (`.ic v(n)=value
    // ...`), "DC" (`.dc target=range [target2=range]`), "Sweeps" (one
    // `.step` names one target).
    var p = try read(schema.SpecOf(.param), "vdd = 1.8V  tr = 20ps\n", .line);
    defer p.deinit();
    try testing.expectEqual(2, p.row.?.defs.len);
    try testing.expectEqualStrings("vdd;tr;", p.fake.opened.items);
    var m = try read(schema.SpecOf(.model), "nch bsim4 type=n vth0=0.45\n", .line);
    defer m.deinit();
    try testing.expectEqual(2, m.row.?.params.len);
    try testing.expectEqualStrings("type;vth0;", m.fake.opened.items);
    var ic = try read(schema.SpecOf(.ic), "v(out)=0.9V v(x1.q)=0\n", .line);
    defer ic.deinit();
    try testing.expectEqual(2, ic.row.?.values.len);
    var dc = try read(schema.SpecOf(.dc), "Vin=lin(0, 1, step=0.1) Vdd=[1, 2]\n", .line);
    defer dc.deinit();
    try testing.expectEqual(2, dc.row.?.axes.len);
    try testing.expectEqual(0, dc.fake.problems.items.len);
    try expectProblems(schema.SpecOf(.dc), "a=[1] b=[2] c=[3]\n", "arity:axes");
    try expectProblems(schema.SpecOf(.param), "\n", "missing_key:defs");
    try expectProblems(schema.SpecOf(.step), "a=[1] b=[2]\n", "arity:axis");
    // `sweep` is a key of `.dc`, so it is no axis.
    var sw = try read(schema.SpecOf(.dc), "sweep=monte(50)\n", .line);
    defer sw.deinit();
    try testing.expectEqual(0, sw.row.?.axes.len);
    try testing.expect(sw.row.?.sweep.? == .monte);
}

test "a settings block continues the statement over lines; a block owner stops at its brace" {
    // Oracle: language.md "Files and statements": "its settings may move
    // into a trailing { }, where line breaks are free"; `.subckt` owns a
    // block of statements.
    var m = try read(schema.SpecOf(.model), "nch bsim4 type=n {\n    vth0 = 0.45\n    tox  = 4n\n}\nR1", .line);
    defer m.deinit();
    try testing.expectEqual(3, m.row.?.params.len);
    try testing.expectEqualStrings("\n", m.rest);
    try testing.expectEqual(0, m.fake.problems.items.len);
    var s = try read(schema.SpecOf(.subckt), "inv (in out) wn=1um {\n", .line);
    defer s.deinit();
    try testing.expectEqualStrings("{", s.rest);
    try testing.expectEqual(1, s.row.?.params.len);
    // A settings block left open is a syntax row at the end of the file.
    var open = try read(Tran, "stop=1 step=2 {\n uic\n", .line);
    defer open.deinit();
    try testing.expect(open.row == null);
    try testing.expectEqual(Code.unexpected, open.fake.problems.items[0].code);
}

test "a call's arguments: positional first, commas between, the closing parenthesis left" {
    // Oracle: language.md "Sweeps and runs": `monte(n, first=k)`,
    // `monte(runs=[10, (20, 30)])`; the review's decision that commas are
    // required in calls.
    var g = try read(runs.Monte, "100, first=11)", .paren);
    defer g.deinit();
    try testing.expectEqualStrings("100", g.text(g.row.?.n.?.v));
    try testing.expectEqualStrings("11", g.text(g.row.?.first.?.v));
    try testing.expectEqualStrings(")", g.rest);
    var t = try read(runs.Monte, "100,\n first=11,\n)", .paren);
    defer t.deinit();
    try testing.expectEqual(0, t.fake.problems.items.len);
    var bad = try read(runs.Monte, "100 first=11)", .paren);
    defer bad.deinit();
    try testing.expect(bad.row == null);
    try testing.expectEqual(Code.unexpected, bad.fake.problems.items[0].code);
    try testing.expectEqual(4, bad.fake.problems.items[0].at);
    // Through a key of a directive: the call's name picks the struct.
    var a = try read(schema.SpecOf(.ac), "freq=dec(1, 10, n=5) sweep=axis(rval, [1, 2])\n", .line);
    defer a.deinit();
    try testing.expect(a.row.?.sweep.? == .axis);
    var w = try read(calls.Pulse, "0, 1.8V, td=1ns, per=4ns)", .paren);
    defer w.deinit();
    try testing.expectEqualStrings("1.8V", w.text(w.row.?.v2.v));
    try testing.expectEqualStrings("4ns", w.text(w.row.?.per.?.v));
    try testing.expect(w.row.?.tr == null);
}

test "rule rows: requires, requires_any, excludes, together, one_of, at_most_one" {
    // Oracle: schema.zig `RuleKind`, applied by hand: a rule that asks for
    // a key (`requires`, `requires_any`, `together`) is
    // `needs_earlier_argument` naming the key that is missing; one that
    // refuses a key (`excludes`, `one_of`, `at_most_one`) is
    // `not_expressible` naming the key that should not be there. The rules
    // themselves from language.md: `.pz`'s four keys come together; `.net` takes
    // `rout` only with `out`; `tstab` selects ngspice's `.pss` form, which
    // needs every key of its row and refuses `settle`; `tones` needs
    // `nharms` or `intmodmax` and refuses `harmonics`; a `.trannoise` is
    // `stop step` or `out`; `cross` takes one of rise, fall, cross.
    try expectProblems(schema.SpecOf(.pz), "in=v(a) out=v(b)\n", "needs_earlier_argument:drive");
    try expectProblems(schema.SpecOf(.pz), "\n", "");
    try expectProblems(schema.SpecOf(.pz), "in=v(a) out=v(b) drive=voltage find=both\n", "");
    try expectProblems(schema.SpecOf(.net), "src=V1 rout=50\n", "needs_earlier_argument:out");
    try expectProblems(schema.SpecOf(.net), "src=V1 out=v(o) rout=50\n", "");
    try expectProblems(schema.SpecOf(.pss), "f0=1 settle=20\n", "needs_earlier_argument:osc");
    try expectProblems(schema.SpecOf(.pss), "f0=1 tstab=1 osc=v(o) points=1 harmonics=1 sciter=1 steadycoeff=1\n", "");
    try expectProblems(schema.SpecOf(.pss), "f0=1 tstab=1 osc=v(o) points=1\n", "needs_earlier_argument:harmonics");
    try expectProblems(schema.SpecOf(.pss), "f0=1 tstab=1 osc=v(o) points=1 harmonics=1 sciter=1 steadycoeff=1 settle=2\n", "not_expressible:settle");
    try expectProblems(schema.SpecOf(.pss), "f0=1 harmonics=3\n", "needs_earlier_argument:tstab");
    try expectProblems(schema.SpecOf(.hb), "tones=[1, 2]\n", "needs_earlier_argument:nharms");
    try expectProblems(schema.SpecOf(.hb), "tones=[1, 2] nharms=[5, 5]\n", "");
    try expectProblems(schema.SpecOf(.hb), "\n", "not_expressible:f0");
    try expectProblems(schema.SpecOf(.hb), "f0=1 tones=[1] nharms=[1]\n", "not_expressible:tones");
    try expectProblems(schema.SpecOf(.hb), "tones=[1] intmodmax=3 osc=v(o)\n", "not_expressible:osc");
    try expectProblems(schema.SpecOf(.hb), "f0=1 subharms=2\n", "needs_earlier_argument:tones");
    try expectProblems(schema.SpecOf(.trannoise), "stop=1\n", "needs_earlier_argument:step");
    try expectProblems(schema.SpecOf(.trannoise), "stop=1 step=1 seed=3\n", "needs_earlier_argument:out");
    // `stop` is field 0 and `out` field 2: the second one given, in field order, is `out`.
    try expectProblems(schema.SpecOf(.trannoise), "out=v(o) stop=1 step=1\n", "not_expressible:out");
    try expectProblems(schema.SpecOf(.lstb), "vsource=Vp\n", "");
    try expectProblems(schema.SpecOf(.lstb), "vp=Vp vn=Vn\n", "needs_earlier_argument:mode");
    try expectProblems(schema.SpecOf(.hbnoise), "out=v(o) freq=dec(1, 2, n=1) sidebands=3\n", "needs_earlier_argument:harmonics");
    try expectProblems(schema.SpecOf(.dout), "nodes=[a] vth=1 vlo=0 states=[(1, \"1\")]\n", "not_expressible:vlo needs_earlier_argument:vhi");
    try expectProblems(schema.SpecOf(.slew), "edge=rise min=1 max=2 nodes=[a] hi=1 lo=0\n", "needs_earlier_argument:hi_th");
    var c = try read(meas.Cross, "v(out), 0.9, rise=1, fall=2)", .paren);
    defer c.deinit();
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("not_expressible:fall", c.problems(&buf));
    var mo = try read(runs.Monte, "runs=[10], first=3)", .paren);
    defer mo.deinit();
    try testing.expectEqualStrings("needs_earlier_argument:n not_expressible:first", mo.problems(&buf));
}

test "the comptime facts of a struct" {
    // Oracle: by hand from the struct: `.tran`'s keys in order, its
    // required keys `stop` and `step`, its one flag `uic`.
    const I = fill_.Info(Tran);
    try testing.expectEqual(6, I.names.len);
    try testing.expectEqual(@as(?u8, 0), I.keys.get("stop"));
    try testing.expectEqual(@as(?u8, 4), I.keys.get("uic"));
    try testing.expectEqual(@as(?u8, null), I.keys.get("Stop"));
    try testing.expectEqual(@as(u64, 0b000011), I.required);
    try testing.expectEqual(@as(u64, 0b010000), I.flags);
    try testing.expect(I.open == null);
    try testing.expect(!I.body);
    const M = fill_.Info(schema.SpecOf(.model));
    try testing.expectEqual(@as(?u8, 2), M.open);
    try testing.expectEqualSlices(u8, &.{ 0, 1 }, M.pos);
    // An open field has no key of its own.
    try testing.expectEqual(@as(?u8, null), M.keys.get("params"));
    try testing.expect(fill_.Info(schema.SpecOf(.subckt)).body);
    const P = fill_.Info(schema.SpecOf(.pss));
    try testing.expectEqual(4, P.rules.len);
    try testing.expectEqual(schema.RuleKind.excludes, P.rules[2].kind);
    // `tstab` is field 4 and `settle` field 3.
    try testing.expectEqual(@as(u64, 1 << 4), P.rules[2].a);
    try testing.expectEqual(@as(u64, 1 << 3), P.rules[2].b);
}

test "an allocation failure anywhere is OutOfMemory, with nothing leaked" {
    // Oracle: std.testing.checkAllAllocationFailures.
    const S = struct {
        fn run(gpa: std.mem.Allocator, src: []const u8) !void {
            var lexed = try lexer.lex(gpa, src);
            defer lexed.deinit(gpa);
            var c: Cursor = .init(src, lexed.tokens.slice());
            var fake: Fake = .{ .gpa = gpa };
            defer fake.deinit();
            _ = fill_.fill(schema.SpecOf(.model), &fake, &c, .line) catch |err| switch (err) {
                error.Syntax => {},
                error.OutOfMemory => return err,
            };
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, S.run, .{"nch bsim4 type=n vth0=0.45 bogus\n"});
}

test "a Many subject takes every value left, and none of them repeats its key" {
    // Oracle: language.md "Structure": `.global <nodes>`, one or more;
    // "Initial conditions and output": `.probe v(out) i(Vdd)`.
    // Regression: every value after the first was `repeated_key` (found
    // by reading the guide's own examples; the test of positional
    // subjects compared a count and no problem list).
    try expectProblems(schema.SpecOf(.global), "vdd vss vbb\n", "");
    try expectProblems(schema.SpecOf(.probe), "v(out) i(Vdd) op(M1, gm)\n", "");
    // A subject that is no Many still repeats.
    try expectProblems(schema.SpecOf(.lib), "\"f\" tt section=ss\n", "repeated_key:section");
}
