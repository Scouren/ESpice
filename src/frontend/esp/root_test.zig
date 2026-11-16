//! Tests of the ESPice reader's entry: files, includes, limits and the
//! language guide. Oracles: docs/using/language.md "Files" read by hand;
//! the guide's own `espice` examples (a spec example: every one reads
//! with no problem); places found by searching the text; named caps
//! (`statements.block_depth_max`, `expr.depth_max`); determinism (two
//! reads compare equal, table by table); std.testing's failing allocator.
//! Run from the top of the worktree: one test reads
//! `docs/using/language.md` and one writes under `.zig-cache/tmp`.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const schema = @import("schema.zig");
const devices = @import("schema_devices.zig");
const rows = @import("rows.zig");
const expr = @import("expr.zig");
const statements = @import("statements.zig");
const root = @import("root.zig");
const Code = core.diag.Code;

// ---- private ----

/// The deck's problems as `code@file:offset`, one per line.
fn problems(a: std.mem.Allocator, deck: *const root.Deck) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (deck.diags.items) |d| try out.print(a, "{t}@{d}:{d}\n", .{ d.code, @backingInt(d.file), d.at });
    return out.items;
}

fn offset(src: []const u8, needle: []const u8) usize {
    return std.mem.find(u8, src, needle).?;
}

/// `n` copies of `piece`, then `tail`, in `a` (an arena).
fn repeated(a: std.mem.Allocator, piece: []const u8, n: usize, tail: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(a, piece.len * n + tail.len);
    for (0..n) |_| out.appendSliceAssumeCapacity(piece);
    out.appendSliceAssumeCapacity(tail);
    return out.items;
}

test "a deck that cannot be read is one row and no statement" {
    // Oracle: by hand: the row is `file_not_found` at the deck's first byte.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const deck = try root.parse(a, testing.io, .{ .path = "no/such/dir/deck.esp" });
    try testing.expectEqualStrings("file_not_found@0:0\n", try problems(a, &deck));
    try testing.expectEqual(0, deck.stmts.len);
    try testing.expectEqual(1, deck.files.len);
    try testing.expect(core.diag.hasError(deck.diags.items));
}

test "included files are read once each, beside the file that names them" {
    // Oracle: language.md "Files", by hand: a relative path is looked for
    // in the working directory, then beside the file that names it, then
    // beside the top deck; every file read is in this language.
    // Regression 17: a measurement of an included file is a name the
    // deck's own `.meas` may use (it was UnsupportedCard).
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const top =
        \\.include "cells/inv.esp"
        \\.lib "models.lib" tt
        \\.lib "models.lib" ff
        \\.include "missing.esp"
        \\.meas tran m2 = m1**2
        \\
    ;
    const inv =
        \\.include "common.esp"
        \\.include "../shared.esp"
        \\.meas tran m1 = max(v(o))
        \\
    ;
    const lib =
        \\.section tt {
        \\    .param corner = 1
        \\}
        \\.section ff {
        \\    .param corner = 2
        \\}
        \\
    ;
    try tmp.dir.createDirPath(io, "cells");
    try tmp.dir.writeFile(io, .{ .sub_path = "top.esp", .data = top });
    try tmp.dir.writeFile(io, .{ .sub_path = "cells/inv.esp", .data = inv });
    try tmp.dir.writeFile(io, .{ .sub_path = "cells/common.esp", .data = ".param c = 1\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "shared.esp", .data = ".param s = 1\n.include \"cells/common.esp\"\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "models.lib", .data = lib });
    const path = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/top.esp", .{tmp.sub_path});
    const deck = try root.parse(a, io, .{ .path = path });

    // Files in the order first named: top, inv, models.lib, common, shared.
    try testing.expectEqual(5, deck.files.len);
    const names = [_][]const u8{ "top.esp", "inv.esp", "models.lib", "common.esp", "shared.esp" };
    for (names, deck.files.items(.path)) |want, got| try testing.expectEqualStrings(want, std.fs.path.basename(got));
    // The one problem: the file that is not there, at its name.
    const want = try std.fmt.allocPrint(a, "file_not_found@0:{d}\n", .{offset(top, "\"missing.esp\"")});
    try testing.expectEqualStrings(want, try problems(a, &deck));
    // Every include statement and its file, in the order read: top's
    // four, then inv's two, then shared's one (`common.esp` again).
    try testing.expectEqualSlices(core.diag.FileId, &.{
        @fromBackingInt(1), @fromBackingInt(2), @fromBackingInt(2), .none,
        @fromBackingInt(3), @fromBackingInt(4), @fromBackingInt(3),
    }, deck.includes.items(.file));
    try testing.expectEqualSlices(core.diag.FileId, &.{
        .top,               .top,               .top,               .top,
        @fromBackingInt(1), @fromBackingInt(1), @fromBackingInt(4),
    }, deck.includes.items(.from));
    // Each file's statements are its own range.
    const first = deck.files.items(.first);
    const end = deck.files.items(.end);
    try testing.expectEqual(5, end[0] - first[0]);
    try testing.expectEqual(3, end[1] - first[1]);
    try testing.expectEqual(4, end[2] - first[2]);
    // m2 is arithmetic over the name m1.
    const m2 = deck.row(.meas, 4);
    const def = deck.item(@TypeOf(m2.def), m2.def, 0);
    try testing.expectEqualStrings("m2", deck.names.str(def.key.n));
    const val: expr.Val = @bitCast(def.val.b.v);
    const ops = deck.tape.slice(deck.exprs.items[val.ix]);
    try testing.expectEqual(3, ops.len);
    try testing.expectEqualStrings("m1", deck.names.str(@fromBackingInt(ops[0].a)));
    try testing.expectEqual(core.expr.Code.pow_real, ops[2].code);
}

test "an error in an included file is also a row at each statement on the way to it" {
    // Oracle: by hand: `include_site` at the statement that reads a file
    // with an error, and at the one that reads that file, up to the deck.
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const top = ".op\n.include \"a.esp\"\n.include \"ok.esp\"\n";
    const file_a = ".param x = 1\n.include \"b.esp\"\n";
    const file_b = ".param y = 1\n.tran stop=1us step=1ns bogus=1\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "top.esp", .data = top });
    try tmp.dir.writeFile(io, .{ .sub_path = "a.esp", .data = file_a });
    try tmp.dir.writeFile(io, .{ .sub_path = "b.esp", .data = file_b });
    try tmp.dir.writeFile(io, .{ .sub_path = "ok.esp", .data = ".param z = 1F\n" });
    const path = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/top.esp", .{tmp.sub_path});
    const deck = try root.parse(a, io, .{ .path = path });
    // Files: top 0, a 1, ok 2, b 3. A warning (1F) makes no include site.
    const want = try std.fmt.allocPrint(a, "include_site@0:{d}\ninclude_site@1:{d}\nfarad_warning@2:{d}\nunknown_key@3:{d}\n", .{
        offset(top, ".include \"a.esp\""), offset(file_a, ".include"), offset(".param z = 1F\n", "1F"), offset(file_b, "bogus"),
    });
    try testing.expectEqualStrings(want, try problems(a, &deck));
}

test "every example of the language guide reads with no problem" {
    // Oracle: the guide is the language's specification; its `espice`
    // examples are spec examples. Names are compared, never counts: the
    // directives no example uses are listed here by name, and each has a
    // statement in statements_test.zig.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const page = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/using/language.md", a, .limited(1 << 22));
    var seen: std.EnumSet(schema.Directive) = .empty;
    var masters: std.EnumSet(devices.Primitive) = .empty;
    var fences = std.mem.splitSequence(u8, page, "```espice\n");
    _ = fences.next();
    var n: u32 = 0;
    while (fences.next()) |rest| : (n += 1) {
        const src = rest[0 .. std.mem.find(u8, rest, "```") orelse rest.len];
        const deck = try root.parse(a, testing.io, .{ .path = "docs/using/example.esp", .bytes = src });
        for (deck.diags.items) |d| {
            // The files the examples name are not on disk.
            if (d.code == .file_not_found) continue;
            const place = core.diag.lineCol(deck.files.items(.bytes)[@backingInt(d.file)], d.at);
            std.debug.print("example {d}, line {d}, column {d}: {t}\n{s}\n", .{ n + 1, place[0], place[1], d.code, src });
            return error.GuideExampleDoesNotRead;
        }
        for (deck.stmts.items(.kind)) |k| if (k.directive()) |d| seen.insert(d);
        for (deck.instances.items(.prim)) |p| masters.insert(p);
    }
    try testing.expect(n >= 20);
    var unused: std.ArrayList(u8) = .empty;
    for (std.enums.values(schema.Directive)) |d| if (!seen.contains(d)) try unused.print(a, "{t} ", .{d});
    try testing.expectEqualStrings("hold edge ", unused.items);
    for (std.enums.values(devices.Primitive)) |p| try testing.expect(masters.contains(p));
}

test "nesting past a cap is one row, never a stack overflow" {
    // Oracle: the named caps. 10,000 nested blocks: blocks 1 to 64 open,
    // the 65th is refused once (`too_deep` at its brace), every statement
    // is still read and every `}` still closes. 10,000 nested parentheses
    // in a value: `too_deep` from the expression reader (`expr.depth_max`).
    // 10,000 nested brackets: `unexpected`, a bracket starts no expression.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const deep = 10_000;
    const open_line = ".if 1 {\n";
    const blocks = try std.mem.concat(a, u8, &.{ try repeated(a, open_line, deep, ""), try repeated(a, "}\n", deep, ".op\n") });
    var deck = try root.parse(a, testing.io, .{ .path = "deck.esp", .bytes = blocks });
    const want = try std.fmt.allocPrint(a, "too_deep@0:{d}\n", .{statements.block_depth_max * open_line.len + offset(open_line, "{")});
    try testing.expectEqualStrings(want, try problems(a, &deck));
    try testing.expectEqual(deep + 1, deck.stmts.len);
    try testing.expectEqual(rows.Kind.of(.op), deck.stmts.items(.kind)[deep]);
    // The outermost block owns every statement but the last.
    try testing.expectEqual(deep, deck.stmts.items(.end)[0]);
    try testing.expectEqual(64, statements.block_depth_max);

    const parens = try std.mem.concat(a, u8, &.{ ".param a = ", try repeated(a, "(", deep, "1"), try repeated(a, ")", deep, "\n.op\n") });
    deck = try root.parse(a, testing.io, .{ .path = "deck.esp", .bytes = parens });
    try testing.expectEqual(1, deck.diags.items.len);
    try testing.expectEqual(Code.too_deep, deck.diags.items[0].code);
    try testing.expectEqual(1, deck.stmts.len);

    const brackets = try std.mem.concat(a, u8, &.{ ".dc x=", try repeated(a, "[", deep, "1"), try repeated(a, "]", deep, "\n.op\n") });
    deck = try root.parse(a, testing.io, .{ .path = "deck.esp", .bytes = brackets });
    try testing.expectEqualStrings("unexpected@0:7\n", try problems(a, &deck));
    try testing.expectEqual(1, deck.stmts.len);
}

test "regression 20: 40,000 bad lines are 80,000 rows in linear time" {
    // Defect 20: 40,000 lines of `.foo ^` took 73.9 s, four times per
    // doubling. Oracle: by hand, each line is `unknown_directive` at its
    // first byte and `spice_operator` at its sixth (`^` is SPICE's power,
    // lexer rule L9); twice the lines may
    // take at most four times as long (a quadratic reader takes four
    // times and more), measured on the monotonic clock.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const line = ".foo ^\n";
    var took: [2]i64 = undefined;
    for ([_]usize{ 40_000, 80_000 }, &took) |n, *ms| {
        const src = try repeated(a, line, n, "");
        const t0 = std.Io.Clock.awake.now(testing.io);
        const deck = try root.parse(a, testing.io, .{ .path = "deck.esp", .bytes = src });
        ms.* = t0.durationTo(std.Io.Clock.awake.now(testing.io)).toMilliseconds();
        try testing.expectEqual(2 * n, deck.diags.items.len);
        for ([_]usize{ 0, 1, n - 1 }) |k| {
            try testing.expectEqual(Code.unknown_directive, deck.diags.items[2 * k].code);
            try testing.expectEqual(k * line.len, deck.diags.items[2 * k].at);
            try testing.expectEqual(Code.spice_operator, deck.diags.items[2 * k + 1].code);
            try testing.expectEqual(k * line.len + 5, deck.diags.items[2 * k + 1].at);
        }
        try testing.expectEqual(0, deck.stmts.len);
    }
    try testing.expect(took[1] <= 4 * took[0] + 200);
    try testing.expect(took[0] < 20_000);
}

test "two reads of the same bytes give the same tables" {
    // Oracle: determinism, table by table.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\.param vdd = 1.8V  half = vdd/2
        \\.subckt inv (in out) wn=1um {
        \\    M1 (out in 0 0) nch w=wn l=180nm
        \\}
        \\X1 (a b) inv wn=2um
        \\V1 (a 0) vsource dc=half wave=pwl(points=[(0, 0), (1ns, vdd)])
        \\.tran stop=10ns step=10ps bogus=1 sweep=monte(10)
        \\.meas tran t1 = cross(v(b), half, fall=1)
        \\
    ;
    const one = try root.parse(a, testing.io, .{ .path = "deck.esp", .bytes = src });
    const two = try root.parse(a, testing.io, .{ .path = "deck.esp", .bytes = src });
    try testing.expectEqualSlices(u32, one.words.items, two.words.items);
    try testing.expectEqualSlices(rows.Kind, one.stmts.items(.kind), two.stmts.items(.kind));
    try testing.expectEqualSlices(u32, one.stmts.items(.row), two.stmts.items(.row));
    try testing.expectEqualSlices(u32, one.stmts.items(.end), two.stmts.items(.end));
    try testing.expectEqualSlices(core.Name, one.nodes.items, two.nodes.items);
    try testing.expectEqualSlices(core.Name, one.instances.items(.master), two.instances.items(.master));
    try testing.expectEqualSlices(f64, one.tape.consts.items, two.tape.consts.items);
    try testing.expectEqualSlices(f64, one.nums.items(.value), two.nums.items(.value));
    try testing.expectEqual(one.tape.ops.items.len, two.tape.ops.items.len);
    for (one.tape.ops.items, two.tape.ops.items) |x, y| try testing.expectEqual(x, y);
    try testing.expectEqualStrings(try problems(a, &one), try problems(a, &two));
    try testing.expect(one.words.items.len > 0);
}

test "an allocation failure anywhere is OutOfMemory, with nothing leaked" {
    // Oracle: std.testing.checkAllAllocationFailures over a deck that
    // takes every path: a block, an instance, a call, a list, a problem.
    const S = struct {
        fn run(gpa: std.mem.Allocator, src: []const u8) !void {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const deck = try root.parse(arena.allocator(), testing.io, .{ .path = "deck.esp", .bytes = src });
            try testing.expect(deck.stmts.len >= 1);
        }
    };
    const src =
        \\.subckt s (a b) c=1 {
        \\    R1 (a b) resistor r=1k tc1=1m
        \\}
        \\V1 (a 0) vsource wave=pulse(0, 1V, td=1ns)
        \\.dc V1=lin(0, 1, step=0.1) bogus=2
        \\.global vdd vss
        \\.foo
        \\
    ;
    try testing.checkAllAllocationFailures(testing.allocator, S.run, .{src});
}

test "a deck given as bytes is read in place, not copied" {
    // Oracle: by hand: the deck's file row is the caller's slice, the same
    // pointer and length. Regression: the bytes were copied into a buffer
    // with 64 bytes of padding that no lexer reads (the vector lexer's
    // block loop stays inside the slice).
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const src: []const u8 = ".op\n";
    const deck = try root.parse(arena.allocator(), testing.io, .{ .path = "deck.esp", .bytes = src });
    try testing.expectEqual(src.ptr, deck.files.items(.bytes)[0].ptr);
    try testing.expectEqual(src.len, deck.files.items(.bytes)[0].len);
    try testing.expect(!@hasDecl(root, "pad"));
    try testing.expectEqual(1, deck.stmts.len);
}
