//! Tests for the model catalog and HDL loader error propagation. Oracles:
//! `byName` and `modelName` as inverses, the declared error of the first
//! bad file in list order with the library left at its built-ins, and the
//! generated Model and Instance types for every alias a models/*.va file
//! declares (each model's file owns its key set; the binder has no table).
const std = @import("std");
const abi = @import("device_abi");
const bind = abi.bind;
const catalog = @import("../catalog.zig");
const params = @import("../catalog/params.zig");
const loader = @import("../loader.zig");
const Library = @import("../Library.zig");

const no_paths: loader.BuildPaths = .{ .work_dir = "", .contract = "", .dyn = "", .gompute = "", .device_abi = "", .core = "" };

/// Catalog models whose models/ file is not `<name>.va`: build.zig's
/// `upstream_models` rows that rename. A file with aliases and no catalog
/// model fails the alias test, so a new rename lands here.
const renamed = std.StaticStringMap([]const u8).initComptime(.{
    .{ "bsimsoi_va", "bsimsoi" },      .{ "l_utsoi", "L_UTSOI_102" },    .{ "hisimhv_va", "hisimhv" },
    .{ "hicumL2_va", "hicumL2_v320" }, .{ "hicumL0", "hicumL0_v2p1p0" }, .{ "mextram", "bjt505" },
    .{ "mextram_t", "bjt505t" },       .{ "mvsg", "mvsg_cmc_5.0.0" },
});

/// The five §9.15 `$simparam` host fields a card can still name (bind.zig's
/// KNOWN GAP D1-simparam).
const simparam_fields = std.StaticStringMap(void).initComptime(.{
    .{"nom_temp__"}, .{"reltol__"}, .{"abstol__"}, .{"vntol__"}, .{"gmin__"},
});

// ---- private ----

/// The card keys .va source `text` declares as §3.4.7 aliases, lowercased
/// as a card hands them over: each `aliasparam` name, and the first
/// argument of each use of a macro whose name holds ALIAS, whatever that
/// macro expands to. Comments are skipped.
fn aliasKeys(arena: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    var keys: std.ArrayList([]const u8) = .empty;
    var macros: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, try uncommented(arena, text), '\n');
    while (lines.next()) |line| {
        const s = std.mem.trimStart(u8, line, " \t");
        if (std.mem.startsWith(u8, s, "`define")) {
            const name = ident(std.mem.trimStart(u8, s["`define".len..], " \t"));
            if (std.ascii.findIgnoreCase(name, "alias") != null) try macros.append(arena, name);
            continue;
        }
        for (0..line.len) |i| {
            const key = ident(aliasAt(line, i, macros.items) orelse continue);
            if (key.len > 0) try keys.append(arena, try std.ascii.allocLowerString(arena, key));
        }
    }
    return keys.items;
}

/// The text after `aliasparam` or after `` `MACRO( `` (one of `macros`)
/// when one starts at `line[i]`, else null.
fn aliasAt(line: []const u8, i: usize, macros: []const []const u8) ?[]const u8 {
    const blank = " \t";
    if (i > 0 and isIdent(line[i - 1])) return null;
    if (std.mem.startsWith(u8, line[i..], "aliasparam")) return std.mem.trimStart(u8, line[i + "aliasparam".len ..], blank);
    if (line[i] != '`') return null;
    const rest = line[i + 1 ..];
    const name = ident(rest);
    for (macros) |m| if (std.mem.eql(u8, name, m)) {
        const args = std.mem.trimStart(u8, rest[name.len..], blank);
        if (args.len == 0 or args[0] != '(') return null;
        return std.mem.trimStart(u8, args[1..], blank);
    };
    return null;
}

/// `text` with every `//` and `/* */` comment blanked.
fn uncommented(arena: std.mem.Allocator, text: []const u8) ![]u8 {
    const out = try arena.dupe(u8, text);
    var i: usize = 0;
    while (i + 1 < out.len) : (i += 1) {
        const line = std.mem.startsWith(u8, out[i..], "//");
        if (!line and !std.mem.startsWith(u8, out[i..], "/*")) continue;
        // A line comment keeps its newline; a block comment ends past `*/`.
        const stop = if (line)
            std.mem.findScalarPos(u8, out, i, '\n') orelse out.len
        else if (std.mem.findPos(u8, out, i + 2, "*/")) |e| e + 2 else out.len;
        @memset(out[i..stop], ' ');
        i = stop - 1;
    }
    return out;
}

fn ident(s: []const u8) []const u8 {
    var n: usize = 0;
    while (n < s.len and isIdent(s[n])) n += 1;
    return s[0..n];
}

fn isIdent(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '$';
}

/// True when a card key `key` binds on `D`'s Model or Instance.
fn binds(comptime D: type, key: []const u8) bool {
    const p = [_]bind.Param{.{ .key = key, .value = null }};
    var hit = [_]bool{false};
    bind.markKnown(D.Model, &p, &hit);
    if (comptime @hasDecl(D, "Instance")) bind.markKnown(D.Instance, &p, &hit);
    return hit[0];
}

/// VerA 0.23.0's own namespace: a field it or the host writes ends `__` or
/// `__retained`, or is the setup latch `su_ok` (VerA codegen/model.zig).
fn veraOwned(name: []const u8) bool {
    return std.mem.endsWith(u8, name, "__") or std.mem.endsWith(u8, name, "__retained") or std.mem.eql(u8, name, "su_ok");
}

/// The first of the frontend's polarity fields a `Model` declares, or null
/// (src/frontend/Circuit/net_devices.zig:67-77 at b788538d, typed by hand).
fn polarityField(comptime Model: type) ?[]const u8 {
    inline for (.{ "typeZ", "typeZ5f", "dev_type", "mtype", "TYPE", "jtype", "ztype", "type_nfet", "ty" }) |field| {
        if (@hasField(Model, field)) return field;
    }
    return null;
}

test "catalog reflects the generated model set" {
    try std.testing.expect(catalog.has("resistor"));
    try std.testing.expect(!catalog.has("does_not_exist"));
}

test "every alias a models/*.va file declares binds on the catalog models built from it" {
    // Oracle: the generated Model and Instance types, through the binder a
    // card goes through. The CMC VBIC 1.3 release defines its ALIAS macro
    // empty, so `ALIAS(dtemp,trise)` declared nothing and a card's dtemp
    // and dta were dropped with no error. Reads models/ from the build root.
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var wrong: std.ArrayList(u8) = .empty;
    const dir = try std.Io.Dir.cwd().openDir(io, "models", .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    var files: usize = 0;
    while (try it.next(io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.name, ".va")) continue;
        const keys = try aliasKeys(a, try dir.readFileAlloc(io, e.name, a, .unlimited));
        if (keys.len == 0) continue;
        files += 1;
        const stem = e.name[0 .. e.name.len - ".va".len];
        var owners: usize = 0;
        inline for (catalog.catalog) |entry| if (comptime @hasDecl(entry.type, "Model")) {
            if (std.mem.eql(u8, renamed.get(entry.name) orelse entry.name, stem)) {
                owners += 1;
                for (keys) |key| if (!binds(entry.type, key)) try wrong.print(a, "{s}: {s}; ", .{ entry.name, key });
            }
        };
        if (owners == 0) try wrong.print(a, "{s}: no catalog model; ", .{e.name});
    }
    try std.testing.expect(files > 0);
    try std.testing.expectEqualStrings("", wrong.items);
}

test "no catalog model binds a card key in VerA's own namespace" {
    // Regression (D1) and the generator for its class: `r1 a 0 1k tc1=1e-3
    // temperature__=400.15` ran the resistor at 127 degC, -0.909 mA for
    // -1 mA, where ngspice 44.2 stops with "unknown parameter
    // (temperature__)". Oracle: VerA's naming rule (`veraOwned`), applied to
    // every field of every catalog model's generated Model and Instance,
    // against the binder a card goes through. The five `$simparam` fields
    // are bind.zig's KNOWN GAP D1-simparam.
    @setEvalBranchQuota(20_000_000);
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var wrong: std.ArrayList(u8) = .empty;
    var checked: usize = 0;
    inline for (catalog.catalog) |e| {
        if (comptime !@hasDecl(e.type, "Model")) continue;
        inline for (.{ "Model", "Instance" }) |half| {
            if (comptime @hasDecl(e.type, half)) {
                inline for (@typeInfo(@field(e.type, half)).@"struct".field_names) |name| {
                    if (comptime veraOwned(name) and !simparam_fields.has(name)) {
                        checked += 1;
                        const key = try std.ascii.allocLowerString(a, name);
                        if (binds(e.type, key)) try wrong.print(a, "{s}.{s}; ", .{ e.name, name });
                    }
                }
            }
        }
    }
    // A capture with zero names means the capture broke.
    try std.testing.expect(checked > 0);
    try std.testing.expectEqualStrings("", wrong.items);
}

test "every model's TNOM and TREF default in degC, the unit a card gives them in" {
    // Oracle: the card's unit. ngspice reads TNOM/TREF in degC and adds
    // CONSTCtoK itself (bjtmpar.c:41-43). A field defaulting near 300 is in
    // kelvin, so it reads a card's `tref=25` as 25 K.
    @setEvalBranchQuota(1_000_000);
    const gpa = std.testing.allocator;
    var wrong: std.ArrayList(u8) = .empty;
    defer wrong.deinit(gpa);
    inline for (catalog.catalog) |e| {
        if (comptime !@hasDecl(e.type, "Model")) continue;
        inline for (.{ "tnom", "tref", "TNOM", "TREF" }) |name| {
            if (comptime @hasField(e.type.Model, name)) {
                const default: f64 = comptime @field(@as(e.type.Model, .{}), name);
                if (!(default > -100 and default < 200)) try wrong.print(gpa, "{s}.{s}={d}; ", .{ e.name, name, default });
            }
        }
    }
    try std.testing.expectEqualStrings("", wrong.items);
}

test "modelName inverts byName" {
    try std.testing.expectEqualStrings("resistor", catalog.modelName(catalog.byName("resistor")).?);
    try std.testing.expectEqual(@as(?[]const u8, null), catalog.modelName(u8));
}

test "loading no files registers nothing" {
    var lib = try Library.init(std.testing.allocator);
    defer lib.deinit();
    try lib.loadWith(std.testing.io, &.{}, no_paths);
    try std.testing.expectEqual(@as(usize, Library.builtin_count), lib.names.items.len);
}

test "the first failing file in list order wins" {
    var lib = try Library.init(std.testing.allocator);
    defer lib.deinit();
    const missing = "/nonexistent-espice-test-dir/missing.va";
    try std.testing.expectError(error.FileNotFound, lib.loadWith(std.testing.io, &.{ missing, "first.sv" }, no_paths));
    try std.testing.expectError(error.UnsupportedHdlExtension, lib.loadWith(std.testing.io, &.{ "first.sv", missing }, no_paths));
    try std.testing.expectEqual(@as(usize, Library.builtin_count), lib.names.items.len);
}

test "parallel model preparation propagates errors" {
    var lib = try Library.init(std.testing.allocator);
    defer lib.deinit();
    try std.testing.expectError(error.UnsupportedHdlExtension, lib.loadWith(
        std.testing.io,
        &.{ "first.sv", "second.vhd" },
        no_paths,
    ));
}

test "the built-in catalog has one descriptor per model, in the order Library registers them" {
    // Oracle: `Library`'s own name list by dense id, `catalog.catalog`, and
    // each model's linked vtable.
    var lib = try Library.init(std.testing.allocator);
    defer lib.deinit();
    try std.testing.expectEqual(@as(usize, Library.builtin_count), catalog.Builtins.count);
    try std.testing.expectEqual(catalog.catalog.len, catalog.builtins.len);
    inline for (catalog.catalog, 0..) |e, i| {
        const d = &catalog.builtins[i];
        errdefer std.debug.print("model {s}\n", .{e.name});
        try std.testing.expectEqualStrings(e.name, d.name);
        try std.testing.expectEqualStrings(lib.names.items[i], d.name);
        try std.testing.expectEqual(i, @as(usize, @backingInt(catalog.Builtins.deviceType(@fromBackingInt(@intCast(i))))));
        const vt: *const abi.DeviceVtable = @ptrCast(@alignCast(d.vtable()));
        try std.testing.expectEqualStrings(e.name, vt.name);
        // The object owns the blob sizes. This root can see a Model one
        // alignment step shorter: VerA's Debug-only tail field (`su_ok`).
        try std.testing.expect(vt.model_size >= d.table.model_size and vt.model_size - d.table.model_size <= @alignOf(e.type.Model));
        try std.testing.expectEqual(vt.instance_size, @as(usize, d.table.instance_size));
        try std.testing.expectEqual(vt.num_ports, @as(u32, d.num_ports));
        try std.testing.expectEqual(vt.n_u, @as(u32, @intCast(d.unknowns.len)));
    }
}

test "every built-in parameter table is sorted and unique, and holds no reserved key" {
    // Oracle: the properties, checked on every row of every model: keys
    // strictly ascending (so sorted, and no two fields answer one key after
    // the lowercase rule), each key lowercase, each found again through
    // `find`, each naming a field a card may write (VerA's naming rule,
    // `veraOwned`, and `mfactor` alone on an Instance), each field inside
    // its blob. A model that broke the case rule would not compile; this
    // names the row if the built table is wrong.
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var wrong: std.ArrayList(u8) = .empty;
    var n_params: usize = 0;
    var n_keys: usize = 0;
    for (catalog.builtins) |*d| {
        const t = d.table;
        n_params += t.params.len;
        n_keys += t.keys.len;
        for (t.keys[0..t.keys.len -| 1], t.keys[@min(1, t.keys.len)..]) |x, y| {
            if (!std.mem.lessThan(u8, x.name, y.name)) try wrong.print(a, "{s}: {s} then {s}; ", .{ d.name, x.name, y.name });
        }
        for (t.keys) |k| {
            const p = t.at(k.param);
            const found = t.find(k.name);
            if (found == null or found.? != k.param) try wrong.print(a, "{s}: {s} not found; ", .{ d.name, k.name });
            if (p.flags.reserved) try wrong.print(a, "{s}: key {s} names a reserved field; ", .{ d.name, k.name });
            for (k.name) |c| if (std.ascii.isUpper(c)) {
                try wrong.print(a, "{s}: key {s} is not lowercase; ", .{ d.name, k.name });
                break;
            };
        }
        for (t.params) |p| {
            const owned = if (p.on == .instance) !std.mem.eql(u8, p.field, "mfactor") else veraOwned(p.field);
            if (owned != p.flags.reserved) try wrong.print(a, "{s}: {s} reserved={}; ", .{ d.name, p.field, p.flags.reserved });
            const size: usize = if (p.on == .model) t.model_size else t.instance_size;
            if (p.offset >= size) try wrong.print(a, "{s}: {s} outside its blob; ", .{ d.name, p.field });
        }
    }
    // A capture with zero names means the capture broke.
    try std.testing.expect(n_params > 20_000);
    try std.testing.expect(n_keys > 20_000);
    try std.testing.expectEqualStrings("", wrong.items);
}

test "every card key of every built-in lands where the model's own object reads it" {
    // Oracle: the object's own binder, compiled with the object's layout
    // (`DeviceVtable.bind_model` and `bind_instance`): it writes a value by
    // key into a blob of the object's size, and the catalog reads the blob
    // back through the offset this compilation reflected. So a host and an
    // object that disagree on a Model's size (bsimsoi_va: 18,168 bytes here,
    // 18,176 in a Debug object) are shown to agree on every field a card
    // can name. An array's own name is the catalog's key, not the object's.
    const gpa = std.testing.allocator;
    var wrong: std.ArrayList(u8) = .empty;
    defer wrong.deinit(gpa);
    var checked: usize = 0;
    var array_names: usize = 0;
    var element: [128]u8 = undefined;
    for (catalog.builtins) |*d| {
        const vt: *const abi.DeviceVtable = @ptrCast(@alignCast(d.vtable()));
        const model = try gpa.alignedAlloc(u8, .@"16", vt.model_size);
        defer gpa.free(model);
        const instance = try gpa.alignedAlloc(u8, .@"16", vt.instance_size);
        defer gpa.free(instance);
        for (d.table.keys) |k| {
            const first = std.fmt.bufPrint(&element, "{s}[0]", .{k.name}) catch continue;
            if (d.table.find(first)) |id| if (id == k.param) {
                array_names += 1;
                continue;
            };
            const p = d.table.at(k.param);
            vt.init_model(model.ptr);
            vt.init_instance(instance.ptr);
            const blob = if (p.on == .model) model else instance;
            const before = params.read(blob, p);
            // A value the field holds exactly and that is not its default.
            const value: f64 = switch (p.kind) {
                .bool => if (before != 0) 0 else 1,
                .f64, .f32 => if (before == 0.5) 0.25 else 0.5,
                else => if (before == 3) 2 else 3, // else: every integer kind holds 2 and 3
            };
            const pair = [_]bind.Param{.{ .key = k.name, .value = value }};
            const status = if (p.on == .model) vt.bind_model(model.ptr, &pair) else vt.bind_instance(instance.ptr, &pair);
            checked += 1;
            if (status != .ok or params.read(blob, p) != value) try wrong.print(gpa, "{s}.{s}; ", .{ d.name, k.name });
        }
    }
    try std.testing.expect(checked > 20_000);
    try std.testing.expect(array_names > 50);
    try std.testing.expectEqualStrings("", wrong.items);
}

test "the arrays of the built-ins: one run of consecutive fields each, and none two-dimensional" {
    // Oracle: the sizes the models declare, read by hand: models/sparam_1.va
    // has `den[0:3*K-1]` with K = 16 (48 elements), `num[0:2*N*N*K-1]` with
    // N = 1 (32) and `d[0:N*N-1]` (1); models/vsource.va has
    // `pwl_times[0:63]` and `pwl_values[0:63]`. Then, for every model: an
    // element key `base[i]` sits i rows after the row its array's key
    // `base` names, inside that row's span.
    const sp = catalog.Builtins.get(.sparam_1).table;
    try std.testing.expectEqual(@as(u16, 48), sp.at(sp.find("den").?).span);
    try std.testing.expectEqual(@as(u16, 32), sp.at(sp.find("num").?).span);
    try std.testing.expectEqual(@as(u16, 1), sp.at(sp.find("d").?).span);
    try std.testing.expect(sp.at(sp.find("den").?).flags.dense);
    const vs = catalog.Builtins.get(.vsource).table;
    try std.testing.expectEqual(@as(u16, 64), vs.at(vs.find("pwl_times").?).span);
    try std.testing.expectEqual(@as(u16, 64), vs.at(vs.find("pwl_values").?).span);
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var wrong: std.ArrayList(u8) = .empty;
    var elements: usize = 0;
    for (catalog.builtins) |*d| {
        const t = d.table;
        for (t.keys) |k| {
            if (std.mem.indexOf(u8, k.name, "][") != null) try wrong.print(a, "{s}: {s} is two-dimensional; ", .{ d.name, k.name });
            if (k.name[k.name.len - 1] != ']') continue;
            const open = std.mem.lastIndexOfScalar(u8, k.name, '[') orelse continue;
            const index = std.fmt.parseInt(u16, k.name[open + 1 .. k.name.len - 1], 10) catch continue;
            elements += 1;
            const base = t.find(k.name[0..open]) orelse {
                try wrong.print(a, "{s}: {s} has no array key; ", .{ d.name, k.name });
                continue;
            };
            if (index >= t.at(base).span or @backingInt(k.param) != @backingInt(base) + index)
                try wrong.print(a, "{s}: {s} is not row {d} of its array; ", .{ d.name, k.name, index });
        }
    }
    try std.testing.expect(elements > 1_000);
    try std.testing.expectEqualStrings("", wrong.items);
}

test "the selection rows hold the frontend's polarity, type and card m rules for every model" {
    // Oracle: the frontend's lists at b788538d, typed here by hand:
    // net_devices.zig:67-77 (`polarityField`), :89-92 (the 15 models whose
    // card `type` drops the model) and :416-421 (what a card's `m` sets).
    const drops = std.StaticStringMap(void).initComptime(.{
        .{"mos1"},       .{"mos2"}, .{"mos3"},  .{"mos6"}, .{"mos9"}, .{"vdmos"}, .{"gummel_poon"}, .{"vbic13_4t"},
        .{"hicumL2_va"}, .{"jfet"}, .{"jfet2"}, .{"mes"},  .{"mesa"}, .{"hfet1"}, .{"hfet2"},
    });
    const card_m = std.StaticStringMap([]const u8).initComptime(.{
        .{ "vdmos", "mj" }, .{ "diode", "m" }, .{ "diode_t", "m" }, .{ "hfet1", "m" }, .{ "hfet2", "m" }, .{ "mesa", "m" },
    });
    var with_polarity: usize = 0;
    var dropping: usize = 0;
    inline for (catalog.catalog, 0..) |e, i| {
        const d = &catalog.builtins[i];
        errdefer std.debug.print("model {s}\n", .{e.name});
        if (d.polarity != .none) {
            with_polarity += 1;
            try std.testing.expectEqualStrings(comptime polarityField(e.type.Model).?, d.table.at(d.polarity_param).field);
        }
        try std.testing.expectEqual(drops.has(e.name), d.type_drops_model);
        dropping += @intFromBool(d.type_drops_model);
        if (card_m.get(e.name)) |key| {
            try std.testing.expectEqual(d.table.find(key).?, d.card_m);
        } else try std.testing.expectEqual(@TypeOf(d.card_m).none, d.card_m);
    }
    try std.testing.expectEqual(@as(usize, 15), dropping);
    try std.testing.expect(with_polarity > 30);
}

test "byFamily and byPrimitive: the language's names to their models" {
    // Oracle: a golden list. Each pair is the family table of the language
    // (src/frontend/lang/model.zig:47-63 at b788538d) resolved by hand
    // through its legacy type: a module name, or a type word and LEVEL of
    // spice.zig. `cpl`, `ltra`, `mosra`, `opt` and `urc` name no single
    // model. The primitives are src/frontend/lang/instance.zig:42-57;
    // `sparam` and `wline` pick a model by port count and have no row.
    const families = [_][2][]const u8{
        .{ "asmesd", "asmesd" },       .{ "asmesd_dio", "asmesd_dio" },   .{ "asmhemt", "asmhemt" },       .{ "b3soidd", "b3soidd" },
        .{ "b3soifd", "b3soifd" },     .{ "bsim1", "bsim1" },             .{ "bsim2", "bsim2" },           .{ "bsim3", "bsim3" },
        .{ "bsim4", "bsim4va" },       .{ "bsimbulk", "bsimbulk" },       .{ "bsimcmg", "bsimcmg" },       .{ "bsimimg", "bsimimg" },
        .{ "bsimsoi", "bsimsoi_va" },  .{ "capacitor", "capacitor" },     .{ "cswitch", "cswitch" },       .{ "diode", "diode" },
        .{ "diode_cmc", "diode_cmc" }, .{ "gummel_poon", "gummel_poon" }, .{ "hfet1", "hfet1" },           .{ "hfet2", "hfet2" },
        .{ "hicuml0", "hicumL0" },     .{ "hicuml2", "hicumL2_va" },      .{ "hisim2", "hisim2_va" },      .{ "hisimhv", "hisimhv_va" },
        .{ "hisimsoi", "hisimsoi" },   .{ "hisimsotb", "hisimsotb" },     .{ "inductor", "inductor" },     .{ "jfet", "jfet" },
        .{ "jfet2", "jfet2" },         .{ "juncap200", "juncap200" },     .{ "l_utsoi", "l_utsoi" },       .{ "mesfet", "mes" },
        .{ "mesa", "mesa" },           .{ "mextram", "mextram" },         .{ "mextram_t", "mextram_t" },   .{ "mos1", "mos1" },
        .{ "mos2", "mos2" },           .{ "mos3", "mos3" },               .{ "mos6", "mos6" },             .{ "mos9", "mos9" },
        .{ "mosvar", "mosvar" },       .{ "mvsg", "mvsg" },               .{ "psp103", "psp103" },         .{ "psp103_nqs", "psp103_nqs" },
        .{ "psp103_t", "psp103t" },    .{ "psp104", "psp104" },           .{ "psp104_nqs", "psp104_nqs" }, .{ "psp104_t", "psp104t" },
        .{ "r2_cmc", "r2_cmc" },       .{ "r3_cmc", "r3_cmc" },           .{ "resistor", "resistor" },     .{ "txl", "txl" },
        .{ "vbic", "vbic13_4t" },      .{ "vdmos", "vdmos" },             .{ "vswitch", "vswitch" },
    };
    const primitives = [_][2][]const u8{
        .{ "bsource", "bsource" },   .{ "capacitor", "capacitor" }, .{ "cccs", "cccs" },     .{ "ccvs", "ccvs" },
        .{ "inductor", "inductor" }, .{ "isource", "isource" },     .{ "mutual", "kinduc" }, .{ "resistor", "resistor" },
        .{ "tline", "tline" },       .{ "vccs", "vccs" },           .{ "vcvs", "vcvs" },     .{ "vsource", "vsource" },
    };
    var with_family: usize = 0;
    var with_primitive: usize = 0;
    for (catalog.builtins) |d| {
        with_family += @intFromBool(d.family.len != 0);
        with_primitive += @intFromBool(d.primitive.len != 0);
    }
    try std.testing.expectEqual(families.len, with_family);
    try std.testing.expectEqual(primitives.len, with_primitive);
    for (families) |pair| {
        errdefer std.debug.print("family {s}\n", .{pair[0]});
        try std.testing.expectEqualStrings(pair[1], catalog.Builtins.get(catalog.Builtins.byFamily(pair[0]).?).name);
    }
    for (primitives) |pair| {
        errdefer std.debug.print("primitive {s}\n", .{pair[0]});
        try std.testing.expectEqualStrings(pair[1], catalog.Builtins.get(catalog.Builtins.byPrimitive(pair[0]).?).name);
    }
    for ([_][]const u8{ "cpl", "ltra", "mosra", "opt", "urc", "nmos", "bsim4va", "" }) |name|
        try std.testing.expectEqual(@as(?catalog.Device, null), catalog.Builtins.byFamily(name));
    for ([_][]const u8{ "sparam", "wline", "diode", "" }) |name|
        try std.testing.expectEqual(@as(?catalog.Device, null), catalog.Builtins.byPrimitive(name));
}
