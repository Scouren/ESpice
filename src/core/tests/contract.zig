//! Tests of the contract types: `design`, `plan`, `report`, `diag` and
//! `no_name`. Types only, so the tests pin widths, sentinels, the
//! catalogue's shape and the few accessors.

const std = @import("std");
const testing = std.testing;
const intern = @import("../intern.zig");
const root = @import("../root.zig");
const design = @import("../design.zig");
const plan = @import("../plan.zig");
const report = @import("../report.zig");
const diag = @import("../diag.zig");

test "no_name is the one id intern never hands out" {
    // Oracle: intern.zig's own bound: ids run 0 .. bytes_max, and
    // bytes_max is maxInt(u32) - 1, so maxInt(u32) is free.
    try testing.expectEqual(@as(u32, 0xffff_ffff), root.no_name.index());
    try testing.expect(intern.bytes_max < root.no_name.index());
    var pool: intern.InternPool = .{};
    defer pool.deinit(testing.allocator);
    const a = try pool.intern(testing.allocator, "a");
    try testing.expect(a != root.no_name);
    try testing.expectEqual(@as(u32, 0), a.index());
}

test "design ids: widths and sentinels" {
    // Oracle: the widths and ranges the spec states for each id.
    try testing.expectEqual(@as(usize, 4), @sizeOf(design.NodeId));
    try testing.expectEqual(@as(usize, 2), @sizeOf(design.ParamId));
    try testing.expectEqual(@as(usize, 4), @sizeOf(design.ModelId));
    try testing.expectEqual(@as(usize, 16), @sizeOf(design.Model));
    try testing.expectEqual(@as(usize, 20), @sizeOf(design.Tape));
    try testing.expectEqual(@as(usize, 20), @sizeOf(design.TextWrite));
    try testing.expectEqual(@as(usize, 24), @sizeOf(design.ListWrite));
    try testing.expectEqual(@as(u32, 0), @backingInt(design.NodeId.ground));
    try testing.expectEqual(@as(u32, 0xffff_ffff), @backingInt(design.NodeId.none));
    try testing.expectEqual(@as(u16, 0xffff), @backingInt(design.ParamId.none));
    try testing.expectEqual(@as(u32, 0xffff_ffff), @backingInt(design.ModelId.none));
    try testing.expectEqual(@as(usize, 4), @sizeOf(design.DeviceId));
    try testing.expectEqual(@as(u32, 0xffff_ffff), @backingInt(design.DeviceId.none));
}

test "a batch's references: refs_per per instance, every column agrees" {
    // Oracle: by hand. Two current-controlled sources of two shown pins,
    // each naming one device: 2 names, 4 pins, 2 refs, count 2. A batch
    // that names none keeps `refs_per` 0 and no refs.
    const N = intern.Name;
    const n0: N = @fromBackingInt(0);
    const g = design.NodeId.ground;
    const two: design.Batch = .{
        .device = @fromBackingInt(0),
        .pins_per = 2,
        .refs_per = 1,
        .names = &.{ n0, n0 },
        .owners = &.{ 0, 0 },
        .model = &.{ .none, .none },
        .pins = &.{ g, g, g, g },
        .first = &.{ 0, 0, 0 },
        .refs = &.{ @fromBackingInt(3), @fromBackingInt(3) },
    };
    const plain: design.Batch = .{ .device = @fromBackingInt(1), .pins_per = 2 };
    try testing.expectEqual(@as(u32, 2), two.count());
    try testing.expectEqual(@as(u8, 0), plain.refs_per);
    try testing.expectEqual(@as(usize, 0), plain.refs.len);
}

test "a batch's columns give its count, a design sums its batches" {
    // Oracle: by hand. Two resistors of two pins and one three-pin device:
    // 2 names, 4 pins, 3 offsets; then 1 name, 3 pins, 2 offsets; 3 devices.
    const N = intern.Name;
    const n0: N = @fromBackingInt(0);
    const g = design.NodeId.ground;
    const two: design.Batch = .{
        .device = @fromBackingInt(0),
        .pins_per = 2,
        .names = &.{ n0, n0 },
        .owners = &.{ 0, 0 },
        .model = &.{ .none, .none },
        .pins = &.{ g, g, g, g },
        .first = &.{ 0, 1, 2 },
    };
    const one: design.Batch = .{
        .device = @fromBackingInt(1),
        .pins_per = 3,
        .names = &.{n0},
        .owners = &.{0},
        .model = &.{@fromBackingInt(0)},
        .pins = &.{ g, g, .none },
        .first = &.{ 2, 2 },
    };
    const empty: design.Batch = .{ .device = @fromBackingInt(2), .pins_per = 4 };
    try testing.expectEqual(@as(u32, 2), two.count());
    try testing.expectEqual(@as(u32, 1), one.count());
    try testing.expectEqual(@as(u32, 0), empty.count());
    const d: design.Design = .{
        .batches = &.{ two, one, empty },
        .param = &.{ @fromBackingInt(0), @fromBackingInt(0) },
        .value = &.{ 1e3, 2e3 },
    };
    try testing.expectEqual(@as(u32, 3), d.deviceCount());
}

test "text and list values have their own rows, owned by a model or an instance" {
    // Oracle: by hand. A model's data file, an instance's data file, and a
    // three-point wave (time, value pairs: six numbers) after a model's
    // two-number list: the wave is rows 2 .. 8 of the shared numbers.
    const path: intern.Name = @fromBackingInt(7);
    const on_model: design.TextWrite = .{ .model = @fromBackingInt(0), .param = @fromBackingInt(5), .text = path };
    const on_instance: design.TextWrite = .{ .batch = 1, .instance = 0, .param = @fromBackingInt(2), .text = path };
    try testing.expect(on_model.model != .none);
    try testing.expectEqual(design.ModelId.none, on_instance.model);
    const matrix: design.ListWrite = .{ .model = @fromBackingInt(0), .param = @fromBackingInt(3), .values = .{ .start = 0, .len = 2 } };
    const wave: design.ListWrite = .{ .batch = 0, .instance = 1, .param = @fromBackingInt(9), .values = .{ .start = 2, .len = 6 } };
    const d: design.Design = .{
        .text_writes = &.{ on_model, on_instance },
        .list_writes = &.{ matrix, wave },
        .list_values = &.{ 50, 75, 0, 0, 1e-9, 1.8, 2e-9, 0 },
    };
    const points = d.list_values[wave.values.start..][0..wave.values.len];
    try testing.expectEqualSlices(f64, &.{ 0, 0, 1e-9, 1.8, 2e-9, 0 }, points);
    try testing.expectEqual(@as(u32, 0), d.deviceCount());
    // One home for each fact: no topology flag on the design.
    try testing.expect(!@hasField(design.Design, "needs_tran_op"));
}

test "live tapes slice their writes out of the shared column" {
    // Oracle: by hand. Tape 0 replaces write rows 100 and 101, tape 1
    // none, tape 2 row 102: first = 0, 2, 2, 3.
    const l: plan.Live = .{
        .tapes = &.{ .{ .start = 0, .len = 1 }, .{ .start = 1, .len = 1 }, .{ .start = 2, .len = 3 } },
        .reads = &.{ .{ .live = true }, .{ .temper = true }, .{ .draws = true } },
        .first = &.{ 0, 2, 2, 3 },
        .writes = &.{ 100, 101, 102 },
    };
    try testing.expectEqual(@as(u32, 3), l.count());
    try testing.expectEqualSlices(u32, &.{ 100, 101 }, l.writesOf(0));
    try testing.expectEqualSlices(u32, &.{}, l.writesOf(1));
    try testing.expectEqualSlices(u32, &.{102}, l.writesOf(2));
    // A plan is written once: nothing waits for the binder.
    try testing.expect(!@hasField(plan.Live, "targets"));
    const none: plan.Live = .{};
    try testing.expectEqual(@as(u32, 0), none.count());
}

test "a plan and a report start empty" {
    // Oracle: the defaults the spec states: no queries, ngspice's
    // tolerances (reltol 1e-3), no temperature, em_recovery 1, and
    // language.md's option table for `maxwarns`, 5. The safe-operating-area
    // limits have one home, the report.
    const p: plan.Plan = .{};
    try testing.expectEqual(@as(usize, 0), p.queries.len);
    try testing.expectEqual(@as(f64, 1e-3), p.defaults.tol.reltol);
    try testing.expectEqual(@as(?f64, null), p.defaults.temp_c);
    try testing.expectEqual(@as(u32, 0), p.variants.count());
    try testing.expect(p.admission.topology.dc_loop == null);
    const r: report.Report = .{};
    try testing.expectEqual(@as(f64, 1), r.em_recovery);
    try testing.expectEqual(@as(usize, 0), r.measures.len);
    try testing.expect(r.emir_file == null);
    try testing.expectEqual(@as(u32, 5), r.soa.max_warns);
    try testing.expectEqual(@as(u32, 0), r.variants.count());
    try testing.expectEqual(@as(?f64, null), r.temp_c);
    try testing.expect(!@hasField(plan.Plan, "soa"));
}

test "the catalogue: every code has a title, its number names its stage" {
    // Oracle: the rule the spec states: codes 1001..6999, the thousands
    // digit the stage (6 is binding), one warning (1008, "1F is one farad").
    var warnings: usize = 0;
    for (std.enums.values(diag.Code)) |code| {
        const number = @backingInt(code);
        try testing.expect(number >= 1001 and number <= 6999);
        const row = diag.info(code);
        try testing.expect(row.title.len != 0);
        warnings += @intFromBool(row.severity == .warn);
    }
    try testing.expectEqual(@as(usize, 1), warnings);
    try testing.expectEqual(diag.Severity.warn, diag.info(.farad_warning).severity);
    try testing.expectEqual(@as(u16, 1004), @backingInt(diag.Code.bare_mega));
    try testing.expectEqual(@as(u16, 1010), @backingInt(diag.Code.bad_escape));
    try testing.expectEqual(@as(u16, 3019), @backingInt(diag.Code.include_site));
    try testing.expectEqual(@as(u16, 5013), @backingInt(diag.Code.error_reached));
    try testing.expectEqual(@as(u16, 6001), @backingInt(diag.Code.out_of_range));
    try testing.expectEqual(@as(u16, 6002), @backingInt(diag.Code.prepare_refused));
    try testing.expectEqual(@as(usize, 16), @sizeOf(diag.Diag));
}

test "hasError: a warning alone is no error" {
    // Oracle: by hand from the severities above.
    const warn: diag.Diag = .{ .code = .farad_warning, .at = 0 };
    const err: diag.Diag = .{ .code = .unknown_key, .at = 4, .len = 3 };
    try testing.expect(!diag.hasError(&.{}));
    try testing.expect(!diag.hasError(&.{warn}));
    try testing.expect(diag.hasError(&.{ warn, err }));
}

test "lineCol: the 1-based line and column of an offset" {
    // Oracle: by hand on "ab\ncd\n": offset 0 is 1:1, offset 4 ('d') is
    // 2:2, offset 6 (the end) is 3:1, offset 2 (the newline) is 1:3.
    const src = "ab\ncd\n";
    try testing.expectEqual(.{ 1, 1 }, diag.lineCol(src, 0));
    try testing.expectEqual(.{ 2, 2 }, diag.lineCol(src, 4));
    try testing.expectEqual(.{ 3, 1 }, diag.lineCol(src, 6));
    try testing.expectEqual(.{ 1, 3 }, diag.lineCol(src, 2));
}
