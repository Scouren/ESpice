//! The templates of a deck: the top level and every `.subckt` an instance
//! reaches, each compiled once however many instances it has. In: a deck
//! read with no error, what it declares (`declare.zig`) and the device
//! table. Out: `Templates`: per template its local nets and its own
//! parameters in the order to evaluate them; per instance its master (a
//! device or a template), each node as a `NetRef`, and each setting as
//! the number its master knows it by with its value, a number or a tape
//! over the template's parameter slots; and one `core.Diag` row per
//! problem. Nothing is expanded here: an instance of a subcircuit is one
//! row, whatever its body holds. A source's settings take the layout of
//! `sources.zig`; each `.tran`'s step and stop are kept for the queries
//! and the sources' defaults. A behavioural source whose value is a
//! `laplace`, `pole` or `delay` form is an instance of the filter device
//! that runs it (`filters.zig`), its control pair two more pins.
//! Cites: docs/using/language.md "Subcircuits", "Parameters and
//! functions" (a name is its own subcircuit's first, then the top
//! level's), "Instances" (nodes in the master's port order); the old
//! reader's src/frontend/Netlist/reader_expand.zig and reader_nets.zig
//! (a port before ground and a `.global` net; 32 levels), which this
//! and `expand.zig` replace; "Behavioural sources" (the forms) and
//! models/vcvs_laplace.va, vcvs_delay.va, vccs_delay.va (the filter
//! devices), replacing src/frontend/Circuit/net_filters.zig.
//!
//! Contents:
//! - `pub const depth_max`, `pub const multiplier`
//! - `pub const NetRef = packed struct(u32)`, `pub const Master = packed struct(u32)`
//! - `pub const Template = struct`, `pub const TInst = struct`, `pub const Key = struct`
//! - `pub const Templates = struct`
//! - `pub const Compiler = struct`: `netOf`, `report` (for `tapes.zig`)
//! - `pub fn compile(arena: Allocator, deck: *const Deck, declared: *Declared, devices: anytype) Allocator.Error!Templates`
//! - `pub fn diagAt(deck: *const Deck, code: core.diag.Code, stmt: u32, arg: u32) core.Diag`

const std = @import("std");
const core = @import("core");
const rows = @import("../esp/rows.zig");
const expr = @import("../esp/expr.zig");
const prims = @import("../esp/schema_devices.zig");
const calls = @import("../esp/schema_calls.zig");
const globals = @import("globals.zig");
const declare = @import("declare.zig");
const sources = @import("sources.zig");
const filters = @import("filters.zig");
const tapes = @import("tapes.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Op = core.expr.Op;
const Deck = rows.Deck;
const Declared = declare.Declared;
const Primitive = prims.Primitive;

/// Subcircuit instances nest at most this many levels below the top
/// level (language.md "Subcircuits"). An instance that would open one
/// more, or that reaches its own subcircuit, is `hierarchy_too_deep`.
pub const depth_max = 32;

/// `Key.key` of the setting `m` of a subcircuit's instance, when the
/// subcircuit's header declares no `m`: the instance's multiplier. Every
/// device below the instance has its own multiplier times this one (the
/// expansion's work); an instance with no such row has 1. No slot is
/// this number.
pub const multiplier: u32 = rows.none;

/// A net as a template names it: a row of the frame every instance of
/// the template has (port k is row k, local k is row `ports + k`), or a
/// row of the nets every level shares (ground is row 0, a `.global` net
/// is row 1 + its name's id). 31 bits hold either: an instance has under
/// 65,536 nodes, so a template that has one has as few ports; and a name
/// pool of `core.intern.bytes_max` bytes holds under 2^30 + 2^25 names
/// (fewer than 2^25 names are shorter than four bytes).
pub const NetRef = packed struct(u32) {
    ix: u31,
    table: enum(u1) { frame, shared },

    /// The reference node: `0`, `gnd`, `ground`.
    pub const ground: NetRef = .{ .ix = 0, .table = .shared };
};

/// What an instance is an instance of: row `ix` of the device table
/// `compile` was given, or template `ix`. 31 bits hold either: a
/// template has its own master name.
pub const Master = packed struct(u32) {
    ix: u31,
    kind: enum(u1) { device, template },
};

/// One template: the top level (row 0) or a `.subckt`. Its rows in each
/// other table are one run.
pub const Template = struct {
    /// Its `.subckt` statement; `rows.none` for the top level.
    stmt: u32,
    /// How many ports it has: rows `0..ports` of its frame.
    ports: u32 = 0,
    /// Its local nets are `Templates.locals[locals..][0..n_locals]`.
    locals: u32 = 0,
    n_locals: u32 = 0,
    /// Its own parameters are rows `slots..slots + n_slots` of `Templates.slots`.
    slots: u32 = 0,
    n_slots: u32 = 0,
    /// Its instances are rows `insts..insts + n_insts` of `Templates.insts`.
    insts: u32 = 0,
    n_insts: u32 = 0,
    /// The subcircuit levels below it: 0 when no instance of it is a
    /// subcircuit's. At most `depth_max`.
    height: u8 = todo,
};

/// One instance statement of a template.
pub const TInst = struct {
    /// Its statement, a row of `Deck.stmts`: its name, and the settings
    /// no `Key` row holds, are read from there.
    stmt: u32,
    master: Master,
    /// Its nodes in the master's port order: `Templates.pins[pins..][0..n_pins]`.
    pins: u32,
    n_pins: u16,
    /// Its settings: rows `keys..keys + n_keys` of `Templates.keys`.
    keys: u32,
    n_keys: u32,
    /// A behavioural expression's row of `Templates.behave`; `rows.none` for any other instance.
    behave: u32 = rows.none,
};

/// One setting of an instance (a row of `Templates.keys`), or one own
/// parameter of a template with its default (a row of `Templates.slots`):
/// a `key=default` of the `.subckt` header or a name a `.param` of its
/// body defines.
pub const Key = struct {
    /// Of a device's instance: the parameter's ordinal
    /// (`core.design.ParamId`). Of a subcircuit's instance, and of an own
    /// parameter: the parameter's slot, its row in the frame of parameter
    /// values every instance of the subcircuit has. Slots number the
    /// header's parameters as written, then the body's. Or `multiplier`;
    /// or, of a source's instance, its plan value k as
    /// `sources.aux_base + k`, which is no write of the device.
    key: u32,
    /// The value: the number; NaN with a `tape` when the value reads a
    /// slot of the template it stands in, a swept name or `temper`.
    number: f64,
    tape: core.expr.Span = .{},
};

/// What `compile` returns. All memory is the arena's. A tape is rows of
/// `Declared.scope.kept` over the constants `Declared.scope.out.consts`.
/// With an error row in `diags` the other tables are not to be read.
/// Hot, read once per instance by the expansion: `pins`, and the `key`,
/// `number` and `tape` columns of `keys` and `slots`. Cold: the rest.
pub const Templates = struct {
    /// Row 0 is the top level; then each `.subckt` in the order an
    /// instance first asked for it.
    list: std.MultiArrayList(Template) = .empty,
    locals: std.ArrayList(core.Name) = .empty,
    /// In the order to evaluate them: a default reads only the slots of
    /// the rows before it in its template.
    slots: std.MultiArrayList(Key) = .empty,
    insts: std.MultiArrayList(TInst) = .empty,
    pins: std.ArrayList(NetRef) = .empty,
    keys: std.MultiArrayList(Key) = .empty,
    /// Every problem, in the order the compile met them.
    diags: std.ArrayList(core.Diag) = .empty,
    /// The step and the stop of each `.tran` statement, in `Declared.order`.
    tran: std.ArrayList([2]f64) = .empty,
    /// One per behavioural source whose value is an expression or a
    /// `table` form (`tapes.compile`), in instance order.
    behave: std.ArrayList(tapes.Behave) = .empty,
};

/// The compile's state: the tables `compile` returns while they grow,
/// and what the template being compiled calls each name.
pub const Compiler = struct {
    arena: Allocator,
    deck: *const Deck,
    declared: *Declared,
    out: Templates = .{},
    /// Per name: the net it is in the template being compiled, a
    /// `NetRef`'s bits; `rows.none` for a name that is no port and no
    /// local yet.
    net: []u32,
    /// Per name: the slot of the own parameter it is in the template
    /// being compiled, `rows.none` for none: what `Scope.value` reads.
    own: []u32,
    /// Per name: an instance of the template being compiled has it.
    seen: []bool,
    /// Per name: the template of the `.subckt` it names, `rows.none`
    /// until an instance asks for it.
    asked: []u32,
    /// The names `net` holds, to forget them after the template.
    nets: std.ArrayList(u32) = .empty,
    params: std.MultiArrayList(Own) = .empty,
    /// The row of the template being compiled, while its runs grow.
    cur: Template = .{ .stmt = rows.none },
    /// Per primitive: its row of the device table, `rows.none` when the
    /// table has none.
    prim: [primitives]u32 = undefined,
    /// The ids of `0`, `gnd` and `ground`, and of the key `m`:
    /// `rows.none` for a spelling the deck never uses.
    ground: [3]u32 = undefined,
    m: u32 = rows.none,
    /// Per row of `filters.filter_models`: its row of the device table,
    /// `rows.none` when the table has none.
    forms: [filters.filter_models.len]u32 = undefined,

    /// Compiles template `t`, `depth` subcircuit levels below the top
    /// level, then every template its instances ask for that none
    /// compiled yet. Its rows in each table are one run: a child's come
    /// after them.
    fn template(c: *Compiler, devices: anytype, t: u32, depth: u32) Allocator.Error!void {
        const deck = c.deck;
        const kinds = deck.stmts.items(.kind);
        const ends = deck.stmts.items(.end);
        const stmt = c.out.list.items(.stmt)[t];
        assert(c.out.list.items(.height)[t] == todo);
        assert(depth <= depth_max);
        c.out.list.items(.height)[t] = open;
        c.cur = .{ .stmt = stmt, .locals = @intCast(c.out.locals.items.len), .slots = @intCast(c.out.slots.len), .insts = @intCast(c.out.insts.len) };
        c.params.shrinkRetainingCapacity(0);
        if (stmt == rows.none) {
            for (c.declared.order) |s| {
                if (kinds[s] == .instance) try c.instance(devices, s);
            }
        } else {
            const sub = deck.row(.subckt, stmt);
            c.cur.ports = sub.ports.len;
            for (0..sub.ports.len) |k| {
                const n = @backingInt(deck.item(@TypeOf(sub.ports), sub.ports, @intCast(k)).n);
                if (c.net[n] != rows.none) try c.report(.duplicate_name, stmt, n);
                c.net[n] = @bitCast(NetRef{ .ix = @intCast(k), .table = .frame });
                try c.nets.append(c.arena, n);
            }
            for (0..sub.params.len) |k| {
                const p = deck.item(@TypeOf(sub.params), sub.params, @intCast(k));
                try c.declareOwn(stmt, p.key.n, p.val.v);
            }
            var s = stmt + 1;
            // Bound: `ends[s] > s`, so every pass moves toward the block's end.
            while (s < ends[stmt]) : (s = ends[s]) {
                if (kinds[s] != rows.Kind.of(.param)) continue;
                const defs = deck.row(.param, s).defs;
                for (0..defs.len) |k| {
                    const d = deck.item(@TypeOf(defs), defs, @intCast(k));
                    try c.declareOwn(s, d.key.n, globals.bitsOf(d.val));
                }
            }
            for (0..c.params.len) |k| try c.place(@intCast(k), 0);
            s = stmt + 1;
            // Bound: as above. A `.model` is read by the pass that reads models.
            while (s < ends[stmt]) : (s = ends[s]) {
                if (kinds[s] == .instance) try c.instance(devices, s) else if (kinds[s] != rows.Kind.of(.param) and kinds[s] != rows.Kind.of(.model)) try c.report(.misplaced, s, 0);
            }
        }
        var row = c.cur;
        row.n_locals = @intCast(c.out.locals.items.len - row.locals);
        row.n_slots = @intCast(c.out.slots.len - row.slots);
        row.n_insts = @intCast(c.out.insts.len - row.insts);
        assert(row.n_slots == c.params.len);
        // What this template calls a name, the next one does not.
        for (c.nets.items) |n| c.net[n] = rows.none;
        c.nets.clearRetainingCapacity();
        for (c.params.items(.name)) |n| c.own[n] = rows.none;
        for (c.out.insts.items(.stmt)[row.insts..]) |s| c.seen[@backingInt(deck.instances.items(.name)[deck.stmts.items(.row)[s]])] = false;
        row.height = 0;
        // Bound: one pass per instance of this template; the recursion is
        // `depth_max` deep at most.
        for (row.insts..row.insts + row.n_insts) |j| {
            const m = c.out.insts.items(.master)[j];
            if (m.kind != .template) continue;
            const h = c.out.list.items(.height)[m.ix];
            // A template being compiled has `open`, more than any height:
            // an instance that reaches its own subcircuit is refused here.
            if (depth == depth_max or (h != todo and depth + 1 + h > depth_max)) {
                try c.report(.hierarchy_too_deep, c.out.insts.items(.stmt)[j], 0);
                continue;
            }
            if (h == todo) try c.template(devices, m.ix, depth + 1);
            row.height = @max(row.height, 1 + c.out.list.items(.height)[m.ix]);
        }
        c.out.list.set(t, row);
    }

    /// Makes `name` an own parameter of the template being compiled, its
    /// default the value bits `bits` of statement `stmt`: the next slot.
    /// A name that is one already is `duplicate_name` and stays the
    /// first.
    fn declareOwn(c: *Compiler, stmt: u32, name: core.Name, bits: u32) Allocator.Error!void {
        const n = @backingInt(name);
        assert(n < c.own.len);
        assert(bits != 0);
        if (c.own[n] == rows.none) c.own[n] = @intCast(c.params.len) else try c.report(.duplicate_name, stmt, n);
        try c.params.append(c.arena, .{ .name = n, .bits = bits, .stmt = stmt });
    }

    /// Gives own parameter `k` its row of `Templates.slots`, after the
    /// row of every own parameter its default reads; `depth` reads below
    /// the parameter being placed. One that reads itself is
    /// `cyclic_parameter`; a read past `globals.depth_max` is `too_deep`.
    fn place(c: *Compiler, k: u32, depth: u32) Allocator.Error!void {
        const p = c.params.get(k);
        assert(depth <= globals.depth_max);
        assert(c.own[p.name] != rows.none);
        if (p.state == .placed) return;
        if (p.state == .open or depth == globals.depth_max) return c.report(if (p.state == .open) .cyclic_parameter else .too_deep, p.stmt, p.name);
        c.params.items(.state)[k] = .open;
        const val: expr.Val = @bitCast(p.bits);
        const one = [1]Op{.{ .code = .param, .a = val.ix }};
        const ops: []const Op = switch (val.tag) {
            .expr => c.deck.tape.slice(c.deck.exprs.items[val.ix]),
            .name => &one,
            else => &.{}, // else: a literal reads nothing
        };
        // Bound: one pass per row of the default; the recursion is
        // `globals.depth_max` deep at most.
        for (ops) |op| {
            if (op.code == .param and c.own[op.a] != rows.none) try c.place(c.own[op.a], depth + 1);
        }
        const v = try c.value(p.stmt, p.bits) orelse globals.Value{ .number = std.math.nan(f64) };
        try c.out.slots.append(c.arena, .{ .key = k, .number = v.number, .tape = v.tape });
        c.params.items(.state)[k] = .placed;
    }

    /// Compiles instance statement `stmt` of the template being compiled
    /// into one `TInst` row with its pins and its settings; or reports
    /// why not: a name the template has already (`duplicate_name`), a
    /// master that is no primitive of the table and no `.subckt`
    /// (`unknown_master`), the wrong number of nodes (`port_count`). A
    /// behavioural source with a filter form is its filter device's
    /// instance (`filter`).
    fn instance(c: *Compiler, devices: anytype, stmt: u32) Allocator.Error!void {
        const deck = c.deck;
        const i = deck.stmts.items(.row)[stmt];
        const inst = deck.instances.get(i);
        const name = @backingInt(inst.name);
        assert(deck.stmts.items(.kind)[stmt] == .instance);
        assert(name < c.seen.len);
        if (c.seen[name]) return c.report(.duplicate_name, stmt, name);
        var dev: u32 = rows.none;
        var sub: u32 = rows.none;
        var master: Master = undefined;
        var n_pins = inst.n_nodes;
        var behave: u32 = rows.none;
        if (inst.prim != .modelled) {
            dev = c.prim[@backingInt(inst.prim)];
            // A filter form's control pair is two more pins of its device.
            if (inst.prim == .bsource) if (filters.filterOf(deck.settings(.bsource, i))) |form| {
                dev = c.forms[form[1]];
                n_pins += 2;
            };
            if (dev == rows.none) return c.report(.unknown_master, stmt, 0);
            if (n_pins < devices[dev].pins_required or n_pins > devices[dev].pins_shown) return c.report(.port_count, stmt, 0);
            master = .{ .ix = @intCast(dev), .kind = .device };
        } else {
            const m = @backingInt(inst.master);
            sub = c.declared.master[m];
            if (sub == rows.none or deck.stmts.items(.kind)[sub] != rows.Kind.of(.subckt)) return c.report(.unknown_master, stmt, m);
            // Only an instance that fits its ports asks for a template, a
            // new row the first time: a template has under 65,536 ports.
            if (inst.n_nodes != deck.row(.subckt, sub).ports.len) return c.report(.port_count, stmt, 0);
            if (c.asked[m] == rows.none) {
                c.asked[m] = @intCast(c.out.list.len);
                try c.out.list.append(c.arena, .{ .stmt = sub });
            }
            master = .{ .ix = @intCast(c.asked[m]), .kind = .template };
        }
        const pins: u32 = @intCast(c.out.pins.items.len);
        const keys: u32 = @intCast(c.out.keys.len);
        for (deck.nodes.items[inst.nodes..][0..inst.n_nodes]) |n| try c.out.pins.append(c.arena, try c.netOf(@backingInt(n)));
        switch (inst.prim) {
            inline else => |p| {
                const s = deck.settings(p, i);
                // An expression picks its device row, and adds its control pins, before its keys.
                if (comptime p == .bsource) if (filters.filterOf(s)) |form| try c.filter(devices, dev, stmt, form[0]) else {
                    const b = try tapes.compile(c, devices, stmt, s) orelse return;
                    dev, n_pins = .{ c.forms[b.row], n_pins + b.n_controls };
                    master.ix, behave = .{ @intCast(dev), @intCast(c.out.behave.items.len - 1) };
                };
                if (p == .modelled) try c.bind(stmt, sub, s) else if (p == .vsource or p == .isource) try c.source(devices, dev, stmt, p, s) else {
                    inline for (comptime typed(p)) |pair| {
                        if (bitsIn(@field(s, pair[0]))) |bits| try c.key(devices, dev, stmt, 0, pair[1], bits);
                    }
                    for (0..s.rest.len) |k| {
                        const kv = deck.item(@TypeOf(s.rest), s.rest, @intCast(k));
                        try c.key(devices, dev, stmt, @backingInt(kv.key.n), deck.names.str(kv.key.n), kv.val.v);
                    }
                }
            },
        }
        try c.out.insts.append(c.arena, .{ .stmt = stmt, .master = master, .pins = pins, .n_pins = n_pins, .keys = keys, .n_keys = @intCast(c.out.keys.len - keys), .behave = behave });
        c.seen[name] = true;
    }

    /// The net node name `n` is in the template being compiled: a port
    /// or a local met before, else ground, else a `.global` net, else a
    /// new local.
    pub fn netOf(c: *Compiler, n: u32) Allocator.Error!NetRef {
        assert(n < c.net.len);
        if (c.net[n] != rows.none) return @as(NetRef, @bitCast(c.net[n]));
        if (std.mem.findScalar(u32, &c.ground, n) != null) return NetRef.ground;
        if (c.declared.global[n]) return .{ .ix = @intCast(n + 1), .table = .shared };
        const ref: NetRef = .{ .ix = @intCast(c.cur.ports + c.out.locals.items.len - c.cur.locals), .table = .frame };
        c.net[n] = @bitCast(ref);
        try c.nets.append(c.arena, n);
        try c.out.locals.append(c.arena, @fromBackingInt(n));
        assert(ref.ix >= c.cur.ports);
        return ref;
    }

    /// Appends one setting of an instance of device row `dev`: the card
    /// key `text` as the ordinal the device knows it by, with the value
    /// bits `bits`. The language's `m` is the device's own `m`, else its
    /// `mfactor`. `name` is the key's id for the row of a key the device
    /// does not declare (`unknown_parameter`), 0 for a typed key.
    fn key(c: *Compiler, devices: anytype, dev: u32, stmt: u32, name: u32, text: []const u8, bits: u32) Allocator.Error!void {
        assert(dev != rows.none);
        assert(text.len > 0);
        var id = devices[dev].resolve(text);
        if (id == null and std.mem.eql(u8, text, "m")) id = devices[dev].resolve("mfactor");
        const ordinal = id orelse return c.report(.unknown_parameter, stmt, name);
        const v = try c.value(stmt, bits) orelse return;
        try c.out.keys.append(c.arena, .{ .key = @backingInt(ordinal), .number = v.number, .tape = v.tape });
    }

    /// Appends the settings `s` of source statement `stmt`, an instance of
    /// device row `dev`, in the layout of `sources.zig`. With a wave: `dc`
    /// (0 when not given), `waveform`, each field of the wave (one left out
    /// at its `sources.Field` value; an argument the device has no field
    /// for is `unknown_parameter` when given), then `pulse_td` parked at
    /// 1e30 for a wave that is no pulse. With none:
    /// `dc` when given, and the parked `pulse_td`, so the pulse a source
    /// does not run makes no breakpoint (the old pass: Circuit/
    /// net_publish.zig `resolvePulseDefaults`). Then a current source's
    /// `m`, the one other key a source takes (the old pass refused the
    /// rest: net_waves.zig `refuseUnknownKey`); any other is
    /// `unknown_parameter`. Last, the plan values, as `sources.aux_base +
    /// k` keys, a port's last (`sources.port_width`).
    fn source(c: *Compiler, devices: anytype, dev: u32, stmt: u32, comptime p: Primitive, s: prims.SpecOf(p)) Allocator.Error!void {
        const deck = c.deck;
        assert(p == .vsource or p == .isource);
        assert(dev != rows.none);
        if (s.wave) |w| {
            try c.fixed(devices, dev, stmt, "dc", bitsIn(s.dc) orelse 0, 0);
            try c.fixed(devices, dev, stmt, "waveform", 0, @floatFromInt(@backingInt(std.meta.activeTag(w)) + 1));
            switch (w) {
                .pwl => |pw| {
                    try c.fixed(devices, dev, stmt, "pwl_len", 0, @floatFromInt(@min(pw.points.len, sources.pwl_cap)));
                    try c.fixed(devices, dev, stmt, "pwl_td", bitsIn(pw.td) orelse 0, 0);
                    try c.fixed(devices, dev, stmt, "pwl_repeat", bitsIn(pw.r) orelse 0, -1);
                },
                inline else => |call, tag| inline for (@typeInfo(@TypeOf(call)).@"struct".field_names, comptime sources.fieldsOf(tag, p == .isource)) |name, f| {
                    const bits = bitsIn(@field(call, name)) orelse 0;
                    if (f[0].len > 0) try c.fixed(devices, dev, stmt, f[0], bits, f[1]) else if (bits != 0) try c.report(.unknown_parameter, stmt, 0);
                },
            }
            if (w != .pulse) try c.fixed(devices, dev, stmt, "pulse_td", 0, 1e30);
        } else {
            if (bitsIn(s.dc)) |bits| try c.key(devices, dev, stmt, 0, "dc", bits);
            if (devices[dev].resolve("pulse_td")) |id| try c.out.keys.append(c.arena, .{ .key = @backingInt(id), .number = 1e30 });
        }
        for (0..s.rest.len) |k| {
            const kv = deck.item(@TypeOf(s.rest), s.rest, @intCast(k));
            const text = deck.names.str(kv.key.n);
            if (p == .isource and std.mem.eql(u8, text, "m")) try c.key(devices, dev, stmt, @backingInt(kv.key.n), text, kv.val.v) else try c.report(.unknown_parameter, stmt, @backingInt(kv.key.n));
        }
        for ([_]?u32{ bitsIn(s.ac), bitsIn(s.acphase) }, 0..) |bits, k| {
            if (bits) |b| try c.aux(stmt, @intCast(k), b, 0);
        }
        if (comptime p == .vsource) for ([_]?prims.Disto{ s.distof1, s.distof2 }, 0..) |tone, k| if (tone) |d| {
            const slot: u32 = 2 + 2 * @as(u32, @intCast(k));
            switch (d) {
                .a => |pair| for ([_]u32{ pair.a.v, pair.b.v }, 0..) |b, q| try c.aux(stmt, slot + @as(u32, @intCast(q)), b, 0),
                .b => |mag| for ([_]u32{ mag.v, 0 }, 0..) |b, q| try c.aux(stmt, slot + @as(u32, @intCast(q)), b, 0),
            }
        };
        if (comptime p == .vsource) if (s.port) |port| {
            const at = sources.shapeOf(deck, stmt).?.auxWidth() - sources.port_width;
            for ([_]?u32{ port.v, bitsIn(s.z0), bitsIn(s.hblin_h), bitsIn(s.hblin_s) }, [_]f64{ 0, 50, 0, 1 }, 0..) |bits, absent, k| try c.aux(stmt, at + @as(u32, @intCast(k)), bits orelse 0, absent);
        };
        const w = s.wave orelse return;
        if (w != .pwl) return;
        for (0..w.pwl.points.len) |k| {
            const pt = deck.item(@TypeOf(w.pwl.points), w.pwl.points, @intCast(k));
            const slot = sources.aux_fixed + 2 * @as(u32, @intCast(k));
            try c.aux(stmt, slot, pt.a.v, 0);
            try c.aux(stmt, slot + 1, pt.b.v, 0);
        }
    }

    /// Appends the pins and the settings of a behavioural source's filter
    /// `form`, an instance of device row `dev` at statement `stmt`: the
    /// control pair (`v(a)` is `v(a, 0)`), then a `laplace` form's
    /// coefficients, element k of `num` and `den` at the array's ordinal
    /// + k; a `pole` form's, multiplied out (`pole`); or a `delay` form's
    /// `td`. A side past `filters.laplace_cap` is `out_of_range`; whether
    /// a transfer is proper is judged per instance (`refs.resolve`).
    fn filter(c: *Compiler, devices: anytype, dev: u32, stmt: u32, form: calls.Form) Allocator.Error!void {
        assert(dev != rows.none);
        assert(c.deck.stmts.items(.kind)[stmt] == .instance);
        const ctl = switch (form) {
            .laplace => |l| l.ctl,
            .pole => |l| l.ctl,
            .delay => |d| d.ctl,
            .table => unreachable, // `filters.filterOf` returns none
        };
        try c.out.pins.append(c.arena, try c.netOf(ctl.a));
        try c.out.pins.append(c.arena, if (ctl.b == rows.none) NetRef.ground else try c.netOf(ctl.b));
        switch (form) {
            .laplace => |l| {
                if (l.num.len > filters.laplace_cap or l.den.len > filters.laplace_cap) return c.report(.out_of_range, stmt, 0);
                try c.array(devices, dev, stmt, "num", l.num);
                try c.array(devices, dev, stmt, "den", l.den);
            },
            .pole => |l| try c.pole(devices, dev, stmt, l),
            .delay => |d| try c.key(devices, dev, stmt, 0, "td", d.td.v),
            .table => unreachable, // as above
        }
    }

    /// Appends a `pole` form's transfer as laplace coefficients at the
    /// arrays' ordinals (`filters.multiply`, roots in the order written).
    /// Its gain and roots are numbers when the template is compiled: one
    /// that reads a subcircuit's parameter is `not_expressible`. More
    /// poles than `filters.roots_max`, more zeros than poles, or a complex
    /// root without its conjugate is `out_of_range`.
    fn pole(c: *Compiler, devices: anytype, dev: u32, stmt: u32, form: calls.Pole) Allocator.Error!void {
        var roots: [2][2 * filters.roots_max]f64 = undefined;
        const lists = [2]@TypeOf(form.zeros){ form.zeros, form.poles };
        var n: [2]u32 = .{ 0, 0 };
        for (lists, &n) |list, *count| count.* = if (list) |l| l.len else 0;
        if (n[1] > filters.roots_max or n[0] > n[1]) return c.report(.out_of_range, stmt, 0);
        const gain = try c.constant(stmt, form.gain.v) orelse return;
        // Bound: two sides of at most `roots_max` roots, two numbers each.
        for (lists, n, &roots) |list, count, *side| for (0..count) |k| {
            const pair = c.deck.item(@TypeOf(list.?), list.?, @intCast(k));
            for ([2]u32{ pair.a.v, pair.b.v }, side[2 * k ..][0..2]) |bits, *x| x.* = try c.constant(stmt, bits) orelse return;
        };
        var num: [filters.laplace_cap]f64 = undefined;
        var den: [filters.laplace_cap]f64 = undefined;
        filters.multiply(gain, roots[0][0 .. 2 * n[0]], roots[1][0 .. 2 * n[1]], num[0 .. n[0] + 1], den[0 .. n[1] + 1]) catch return c.report(.out_of_range, stmt, 0);
        for ([2][]const u8{ "num", "den" }, [2][]const f64{ num[0 .. n[0] + 1], den[0 .. n[1] + 1] }) |text, values| {
            const first = devices[dev].resolve(text) orelse return c.report(.unknown_parameter, stmt, 0);
            for (values, 0..) |v, k| try c.out.keys.append(c.arena, .{ .key = @as(u32, @backingInt(first)) + @as(u32, @intCast(k)), .number = v });
        }
    }

    /// The value bits `bits` of statement `stmt` as a number now: null,
    /// with its row reported, for one that has none or that reads a
    /// subcircuit's parameter, a swept name or `temper` (`not_expressible`).
    fn constant(c: *Compiler, stmt: u32, bits: u32) Allocator.Error!?f64 {
        const v = try c.value(stmt, bits) orelse return null;
        assert(v.tape.len > 0 or !std.math.isNan(v.number));
        if (v.tape.len == 0) return v.number;
        try c.report(.not_expressible, stmt, 0);
        return null;
    }

    /// Appends element k of `list` as element k of device row `dev`'s
    /// array parameter `text`: its key's ordinal, which names the first
    /// element (descriptor.zig `spanOf`), + k. An array the device lacks
    /// is `unknown_parameter`.
    fn array(c: *Compiler, devices: anytype, dev: u32, stmt: u32, comptime text: []const u8, list: anytype) Allocator.Error!void {
        const first = devices[dev].resolve(text) orelse return c.report(.unknown_parameter, stmt, 0);
        assert(list.len <= filters.laplace_cap);
        assert(@as(u32, @backingInt(first)) + list.len < sources.aux_base);
        // Bound: one pass per element, `filters.laplace_cap` at most.
        for (0..list.len) |k| {
            const v = try c.value(stmt, c.deck.item(@TypeOf(list), list, @intCast(k)).v) orelse continue;
            try c.out.keys.append(c.arena, .{ .key = @as(u32, @backingInt(first)) + @as(u32, @intCast(k)), .number = v.number, .tape = v.tape });
        }
    }

    /// Appends the write of device key `text` in a source's layout: the
    /// value bits `bits`, or the number `absent` when `bits` is 0. A key
    /// the device lacks is `unknown_parameter`.
    fn fixed(c: *Compiler, devices: anytype, dev: u32, stmt: u32, text: []const u8, bits: u32, absent: f64) Allocator.Error!void {
        assert(dev != rows.none);
        assert(text.len > 0);
        if (bits != 0) return c.key(devices, dev, stmt, 0, text, bits);
        const id = devices[dev].resolve(text) orelse return c.report(.unknown_parameter, stmt, 0);
        try c.out.keys.append(c.arena, .{ .key = @backingInt(id), .number = absent });
    }

    /// Appends plan value `slot` of source statement `stmt`: the value
    /// bits `bits`, or the number `number` when `bits` is 0.
    fn aux(c: *Compiler, stmt: u32, slot: u32, bits: u32, number: f64) Allocator.Error!void {
        assert(c.deck.stmts.items(.kind)[stmt] == .instance);
        assert(slot < multiplier - sources.aux_base);
        if (bits == 0) return c.out.keys.append(c.arena, .{ .key = sources.aux_base + slot, .number = number });
        const v = try c.value(stmt, bits) orelse return;
        try c.out.keys.append(c.arena, .{ .key = sources.aux_base + slot, .number = v.number, .tape = v.tape });
    }

    /// Appends the settings `s` of an instance of the `.subckt`
    /// statement `sub`: each key is a parameter of the subcircuit's
    /// header, by its place there; `m`, when the header declares none,
    /// is the instance's `multiplier`. Any other key, and `off`, is
    /// `unknown_parameter`; a string value is `wrong_kind`.
    fn bind(c: *Compiler, stmt: u32, sub: u32, s: prims.Modelled) Allocator.Error!void {
        const deck = c.deck;
        const formals = deck.row(.subckt, sub).params;
        assert(deck.stmts.items(.kind)[stmt] == .instance);
        assert(sub < deck.stmts.len);
        if (s.off) try c.report(.unknown_parameter, stmt, 0);
        for (0..s.params.len) |k| {
            const kv = deck.item(@TypeOf(s.params), s.params, @intCast(k));
            // Bound: one pass per parameter of the header.
            const slot: u32 = for (0..formals.len) |j| {
                if (deck.item(@TypeOf(formals), formals, @intCast(j)).key.n == kv.key.n) break @intCast(j);
            } else if (@backingInt(kv.key.n) == c.m) multiplier else {
                try c.report(.unknown_parameter, stmt, @backingInt(kv.key.n));
                continue;
            };
            const bits = switch (kv.val) {
                .a => {
                    try c.report(.wrong_kind, stmt, @backingInt(kv.key.n));
                    continue;
                },
                .b => |e| e.v,
            };
            const v = try c.value(stmt, bits) orelse continue;
            try c.out.keys.append(c.arena, .{ .key = slot, .number = v.number, .tape = v.tape });
        }
    }

    /// The value bits `bits` of statement `stmt` in the template being
    /// compiled: a number, or a tape when the value reads an own
    /// parameter, a swept name, `temper` or a distribution. Null when it
    /// has none, with its row reported.
    fn value(c: *Compiler, stmt: u32, bits: u32) Allocator.Error!?globals.Value {
        const scope = &c.declared.scope;
        assert(stmt < c.deck.stmts.len);
        assert(bits != 0);
        // A literal needs no scope: the usual setting of a flat deck.
        if (c.deck.number(bits)) |n| return .{ .number = n.value };
        const v = try scope.value(bits, c.own) orelse {
            try c.report(scope.refusal.code, stmt, scope.refusal.arg);
            return null;
        };
        if (v.tape.len > 0 or !std.math.isNan(v.number)) return v;
        try c.report(.not_a_number, stmt, 0);
        return null;
    }

    /// Appends one problem at statement `stmt` (`diagAt`).
    pub fn report(c: *Compiler, code: core.diag.Code, stmt: u32, arg: u32) Allocator.Error!void {
        const before = c.out.diags.items.len;
        try c.out.diags.append(c.arena, diagAt(c.deck, code, stmt, arg));
        assert(c.out.diags.items.len == before + 1);
    }
};

/// `Template.height` of a template an instance asked for that is not
/// compiled yet, and of the ones being compiled.
const todo: u8 = 255;
const open: u8 = 254;
const primitives = @typeInfo(Primitive).@"enum".field_names.len;

comptime {
    assert(@sizeOf(NetRef) == 4);
    assert(@sizeOf(Master) == 4);
    assert(depth_max < open);
}

/// One own parameter of the template being compiled, as written: row k
/// is slot k.
const Own = struct { name: u32, bits: u32, stmt: u32, state: enum(u8) { unseen, open, placed } = .unseen };

/// Compiles the top level of `deck` and every `.subckt` its instances
/// reach. `devices` is the device table, a slice or an array pointer:
/// each row has `primitive: []const u8` (the primitive master that
/// selects it, or ""), `pins_shown: u8`, `pins_required: u8` and
/// `resolve(key: []const u8)`, which returns the ordinal a lower-case
/// card key names (an `enum(u16)`) or null. That is the catalog's
/// `Descriptor` (src/device/catalog/descriptor.zig) or a test's table.
/// `declared` is `declare`'s result for the same deck: its scope gives
/// every value, and grows by each tape kept. Fails only with
/// `OutOfMemory`; every other problem is a row of `Templates.diags`.
pub fn compile(arena: Allocator, deck: *const Deck, declared: *Declared, devices: anytype) Allocator.Error!Templates {
    const names = deck.names.offs.items.len -| 1;
    assert(declared.master.len == names);
    assert(declared.global.len == names);
    var c: Compiler = .{ .arena = arena, .deck = deck, .declared = declared, .net = try arena.alloc(u32, names), .own = try arena.alloc(u32, names), .seen = try arena.alloc(bool, names), .asked = try arena.alloc(u32, names) };
    @memset(c.net, rows.none);
    @memset(c.own, rows.none);
    @memset(c.seen, false);
    @memset(c.asked, rows.none);
    inline for (@typeInfo(Primitive).@"enum".field_names, 0..) |name, p| {
        c.prim[p] = for (devices, 0..) |*d, k| {
            if (std.mem.eql(u8, d.primitive, name)) break @intCast(k);
        } else rows.none;
    }
    for ([_][]const u8{ "0", "gnd", "ground" }, &c.ground) |text, *id| id.* = if (deck.names.find(text)) |n| @backingInt(n) else rows.none;
    if (deck.names.find("m")) |n| c.m = @backingInt(n);
    // A test's table may carry no model names: then it has no filter device.
    @memset(&c.forms, rows.none);
    if (comptime @hasField(@TypeOf(devices[0]), "name")) for (filters.filter_models, &c.forms) |model, *row| {
        for (devices, 0..) |*d, k| {
            if (std.mem.eql(u8, d.name, model)) row.* = @intCast(k);
        }
    };
    try c.out.list.append(arena, .{ .stmt = rows.none });
    try c.template(devices, 0, 0);
    assert(c.out.list.items(.height)[0] <= depth_max);
    // Each `.tran`'s step and stop: a time of 0 or less is out of range.
    for (declared.order) |s| {
        if (deck.stmts.items(.kind)[s] != rows.Kind.of(.tran)) continue;
        const t = deck.row(.tran, s);
        var both: [2]f64 = undefined;
        for ([2]u32{ t.step.v, t.stop.v }, &both) |bits, *x| x.* = try declared.scope.number(bits) orelse blk: {
            try c.report(declared.scope.refusal.code, s, declared.scope.refusal.arg);
            break :blk 1;
        };
        if (!(both[0] > 0 and both[1] > 0)) try c.report(.out_of_range, s, 0);
        try c.out.tran.append(arena, both);
    }
    return c.out;
}

/// The row of problem `code` at statement `stmt` of `deck`, with `arg`:
/// in the file whose run of statements holds it (esp/root.zig: each
/// file's statements are one run of rows). The expansion reports through
/// it too.
pub fn diagAt(deck: *const Deck, code: core.diag.Code, stmt: u32, arg: u32) core.Diag {
    const files = deck.files;
    assert(core.diag.info(code).severity == .err);
    assert(stmt < deck.stmts.len);
    // Bound: one pass per file.
    const file = for (files.items(.first), files.items(.end), 0..) |first, end, f| {
        if (first <= stmt and stmt < end) break f;
    } else unreachable; // every statement row is in one file's run
    return .{ .code = code, .file = @fromBackingInt(@as(u16, @intCast(file))), .at = deck.stmts.items(.at)[stmt], .arg = arg };
}

// ---- private ----

/// The typed settings of primitive `p` this file compiles: the
/// language's key, then the device's. A source's are `Compiler.source`'s;
/// a reference's are read by the pass that owns them.
/// Asserts, when the file compiles, that each language key is a setting
/// of the primitive.
fn typed(comptime p: Primitive) []const [2][]const u8 {
    const pairs: []const [2][]const u8 = switch (p) {
        .resistor => &[_][2][]const u8{.{ "r", "r" }},
        .capacitor => &[_][2][]const u8{.{ "c", "c" }},
        .inductor => &[_][2][]const u8{.{ "l", "l" }},
        .vcvs => &[_][2][]const u8{.{ "gain", "gain" }},
        .vccs => &[_][2][]const u8{.{ "gm", "gain" }},
        .tline => &[_][2][]const u8{ .{ "z0", "z0" }, .{ "td", "td" }, .{ "f", "f" }, .{ "nl", "nl" } },
        .mutual => &[_][2][]const u8{.{ "k", "k" }},
        .cccs => &[_][2][]const u8{.{ "gain", "gain" }},
        .ccvs => &[_][2][]const u8{.{ "r", "gain" }},
        else => &[_][2][]const u8{}, // else: no typed setting of this file's
    };
    for (pairs) |pair| {
        assert(@hasField(prims.SpecOf(p), pair[0]));
        assert(pair[1].len > 0);
    }
    return pairs;
}

/// The value bits of a typed setting, null when the statement does not
/// give it. A value slot holds a number, a name or an expression.
fn bitsIn(slot: anytype) ?u32 {
    const bits: u32 = if (@typeInfo(@TypeOf(slot)) == .optional) (slot orelse return null).v else slot.v;
    assert(@as(expr.Val, @bitCast(bits)).tag != .none);
    assert(@as(expr.Val, @bitCast(bits)).tag != .call);
    return bits;
}
