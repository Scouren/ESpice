//! Netlist to Builder: the card pass. In: a parsed `Netlist` and a
//! `Builder`. Out: every card's device instances on the Builder, plus the
//! source, branch, port and probe tables the deck's queries resolve
//! against (`publish`), on circuit rows after the freeze (`frozenRow`).
//! Cites: ngspice CKTsetup, vsrcload.c, vsrcacld.c, acan.c, cccsset.c.
//!
//! Contents:
//! - `pub const NetBuilder`
//! - `pub const VCard`
//! - `pub fn init(arena: std.mem.Allocator, b: *builder.Builder, nl: Netlist) !NetBuilder`
//! - `pub fn rowOf(self: *NetBuilder, v: netlist.VertexId) !u32`
//! - `pub fn frozenRow(self: *const NetBuilder, net: u32) u32`
//! - `pub fn boundPmos(self: *const NetBuilder, row: u32) bool`
//! - `pub fn tagSubcircuitNodes(self: *NetBuilder) !void`
//! - `pub const Published`
//! - `pub fn publish(self: *NetBuilder, arena: std.mem.Allocator, circuit: *const Circuit, perm: ?[]const u32) !Published`
//! - `pub fn build(self: *NetBuilder) !void`
//! - `pub fn failed(self: *const NetBuilder, dev: Device, err: anytype) @TypeOf(err)`
//! - `pub fn loadedType(lib: *const Library, dev: Device) ?DeviceType`
//! - `pub fn setParam(comptime D: type, model: *D.Model, instance: *D.Instance, comptime field: []const u8, value: f64) !bool`
//! - `pub fn subject(self: *const NetBuilder, buf: []u8, dev: Device, err: anyerror) ?[]const u8`

const std = @import("std");
const core = @import("core");
const requests = core.query;
const numerics = core.numerics;
const devices = @import("spice.zig");
const device = @import("device");
const netlist = @import("netlist");
const Netlist = netlist.Netlist;
const Device = Netlist.View;
const Model = netlist.Model;
const Kv = netlist.Kv;
const Value = netlist.Value;
const Op = netlist.expr.Op;
const batch = device.abi;
const Library = device.Library;
const DeviceType = batch.DeviceType;
const castField = batch.bind.castField;
const markGiven = batch.bind.markGiven;

const GROUND = core.GROUND;
const Circuit = device.Circuit;
const Proto = batch.Proto;

const net_branches = @import("net_branches.zig");
const net_card = @import("net_card.zig");
const net_publish = @import("net_publish.zig");
const net_dyn = @import("net_dyn.zig");
const net_topology = @import("net_topology.zig");
const net_cards = @import("net_cards.zig");
const rc_reduce = @import("rc_reduce.zig");
const builder = @import("../Circuit.zig");
const Builder = builder.Builder;

/// Netlist to Builder: one pass over the cards, recording the source,
/// branch and port tables the deck's queries resolve against. Rows it
/// records are pre-permutation; `prepare.build` maps them after the freeze.
pub const NetBuilder = struct {
    /// Scratch for everything recorded here; dies after `prepare.build`.
    arena: std.mem.Allocator,
    /// The circuit under construction; every row recorded here is one of its.
    /// Dangles once `Builder.compile` consumes it: `publish` and `frozenRow`
    /// never read it.
    b: *builder.Builder,
    /// The parsed deck. Names recorded here borrow its arena.
    nl: Netlist,
    /// Circuit row of each net, 0 until a device touches it (ground is 0
    /// anyway). Rows follow stamping order, not net order.
    rows: []u32,
    /// Per control name, how many F/H/W cards sense it. The first V card of
    /// that name takes the count, as `resolveDeferred` binds the first.
    sensors: std.StringHashMapUnmanaged(u32),

    /// One row per V card.
    v: std.MultiArrayList(VCard) = .empty,
    /// One row per V card with a `portnum` (vsrcdefs.h:104-105), in card
    /// order: `num` is the 1-based `.sp` index, `ref` the card's n− row,
    /// which a balanced port's two legs must share (`port.neg` is the end
    /// of the source chain, a hidden tap when the card is sensed).
    /// Its own table, not a `VCard` column, as almost no V card is a port.
    ports: std.ArrayList(struct { num: u16, ref: u32, port: requests.Port }) = .empty,
    /// Branch-current probes other than V and L cards. ngspice gives every
    /// MNA branch unknown an `i(<card>)` column (vcvsset.c:41-46,
    /// ccvsset.c:41-46, asrcsetup.c:78-83 for a V-mode B); F, G, S and an
    /// I-mode B have no branch.
    br: std.MultiArrayList(struct { name: []const u8, row: u32 }) = .empty,
    /// `R2 2 0 5K ac=15k`: an AC-only resistance (ngspice restemp.c:112-118),
    /// keyed by card because instance ordinals only exist after the freeze.
    ac_res: std.MultiArrayList(struct { name: []const u8, value: f64 }) = .empty,
    /// `R2 2 0 1k noisy=0`: a quiet resistor, as its row in `Builder.cards`,
    /// which the freeze renumbers in place. Published as `DeckOptions.quiet`.
    quiet: std.ArrayList(u32) = .empty,
    /// Model cards that set a noise-only key ESPice does not model at a
    /// value that is not inert (`core.NoiseGap`), in card order: published
    /// as `Deck.noise_gaps`, which refuses `.noise` and nothing else.
    /// `net_devices.boundCard` appends, once per model row.
    noise_gaps: std.ArrayList(core.NoiseGap) = .empty,
    /// What the topology check found (`net_topology`), names borrowed from
    /// the deck and the Builder: published as `Deck.topology`.
    topology: core.Topology = .{},
    /// One row per I card. An I source has no branch row, so a `.tf` driven
    /// from one excites the node pair.
    i: std.MultiArrayList(struct { name: []const u8, pos: u32, neg: u32 }) = .empty,
    /// One row per V and I card, a zero phasor when it has no `AC` spec; all
    /// rows drive one rhs (ngspice CKTacLoad, acan.c:471-490). A row subtracts at `pos` and adds at `neg`
    /// under Circuit.rhs's residual sign: an I card is (n+, n-), a V card only
    /// drives its branch row (vsrcacld.c:175), so (GROUND, branch).
    ac: std.MultiArrayList(requests.Sens.AcSource) = .empty,
    /// One row per L card; `value` is the inductance, for a K card's M = k*sqrt(L1*L2),
    /// and `model` the bound inductor, whose temperature inputs that M follows.
    l: std.MultiArrayList(struct {
        name: []const u8,
        branch: u32,
        value: f64,
        model: if (@hasDecl(devices.inductor, "Model")) devices.inductor.Model else void,
    }) = .empty,
    /// C and L `ic=` (ngspice CAPinitCond, INDinitCond) as rows for a `uic`
    /// start: a C's n+ row (n- negated when n+ is ground), an L's branch row.
    dev_ic: std.ArrayList(core.Ic) = .empty,
    /// F/H/W/K cards, added after every other card so V and L rows exist.
    deferred: std.ArrayList(Device) = .empty,
    /// Card name to its first branch row, V rows before L rows before `br`
    /// rows: a value `k` below `v.len` is V row `k`, then L row
    /// `k - v.len`, then `br` row `k - v.len - l.len`. `resolveDeferred`
    /// builds it once the V and L tables are complete; the first
    /// `branch_indexed` `br` rows are in it.
    branch_index: std.StringHashMapUnmanaged(u32) = .empty,
    branch_indexed: usize = 0,
    /// Per `Netlist.models` row, the Model its card binds to (`.{}`, the
    /// card's pairs, its polarity), bound on first use and copied per
    /// instance: a BSIM4 bin card is ~270 pairs against ~1000 fields.
    bound_cards: []?BoundCard,
    /// A device card's bound result by its inputs (`memoKey`): the Model
    /// row its type's store holds, its Instance and collapse map. A later
    /// card with the same inputs skips binding, `derive`, `collapse` and
    /// the store's row hash and compare (7.5).
    memo: std.StringHashMapUnmanaged(Memo) = .empty,
    memo_key: std.ArrayList(u8) = .empty,

    /// The first `.tran` card's TSTEP and TSTOP, ngspice's TRANinit values
    /// for `resolvePulseDefaults`; 1 ns and 1e30 s without one.
    tran_step: f64 = 1e-9,
    tran_stop: f64 = 1e30,

    /// First stamped V card's positive node and branch row, the `.op` ladder's anchor.
    source_node: u32 = GROUND,
    source_branch: u32 = GROUND,

    /// `.option rcreduce`'s plan: `build` skips the cards it absorbs and
    /// stamps its elements instead. Null stamps every card as written.
    reduce: ?*const rc_reduce.Plan = null,

    /// Topology check (ngspice CKTsetup-class), indexed by row; only rows of
    /// netlist nets are `seen`. `comp` is a union-find over the DC paths
    /// (every element but capacitors and current sources joins its pins), so
    /// a node whose component lacks ground has no DC path, however many
    /// elements touch it (#90). V and L cards are DC shorts: `uf`/`pot` form
    /// a weighted union-find with `pot` = v(x) - v(parent), and a loop of
    /// shorts is an error when its KVL sum is inconsistent (V1=5 parallel to
    /// V2=3) or when V sources alone close it (#70).
    topo: std.MultiArrayList(struct { seen: bool, comp: u32, uf: u32, pot: f64 }) = .empty,
    /// I cards as rows and DC value, for the current balance of each
    /// component without a DC path.
    topo_isrc: std.ArrayList(struct { pos: u32, neg: u32, dc: f64 }) = .empty,

    /// A V card as the queries and the F/H/W cards see it.
    pub const VCard = struct {
        name: []const u8,
        /// `pos`/`neg`: the node pair, which is the control port of an F/H/W sensing it.
        pos: u32,
        neg: u32,
        /// Branch-current row.
        branch: u32,
        /// A sensed source drives `pos` to `tap`, and its sensors' 0 V
        /// control branches chain from `tap` to `neg`, so each carries the
        /// source's whole current (ngspice cccsset.c reads that branch).
        /// `tap` is the next sensor's cp; `sensors` how many are still to come.
        tap: u32,
        sensors: u32,
        /// `DISTOF1 [mag [phase]]`, `.disto`'s F1 drive (ngspice
        /// cktdisto.c:100-117), phase in degrees. `{0, 0}` when not given.
        distof1: [2]f64,
        /// `DISTOF2 [mag [phase]]`, the F2 drive of a two-tone `.disto`.
        distof2: [2]f64,

        // A SoA row: 68 bytes over its columns (it held a 42-byte port too).
        comptime {
            if (@sizeOf(usize) == 8) std.debug.assert(@sizeOf(VCard) == 72);
        }
    };

    /// A builder over `nl` writing into `b`; both must outlive it.
    /// Reserves `b`'s label capacity for every net.
    pub fn init(arena: std.mem.Allocator, b: *builder.Builder, nl: Netlist) !NetBuilder {
        try b.reserveNodes(nl.graph.vertexCount());
        // The cards `resolveDeferred` hands to addBranchRef, and no others:
        // a sensor counted here and never added would leave its chain open.
        var sensors: std.StringHashMapUnmanaged(u32) = .empty;
        for ("fhw") |letter| for (nl.bucket(letter)) |e| {
            const d = nl.device(e);
            // A W card with `key=value` fields is an RLGC line
            // (card_table.isDataElement), and an HDL card is not deferred.
            if (letter == 'w' and d.kv.len != 0) continue;
            if (loadedType(b.lib, d) != null) continue;
            const name = Value.nameAt(d.positional, 0) orelse continue;
            const entry = try sensors.getOrPut(arena, name);
            entry.value_ptr.* = if (entry.found_existing) entry.value_ptr.* + 1 else 1;
        };
        const rows = try arena.alloc(u32, nl.graph.vertexCount());
        @memset(rows, 0);
        const cards = try arena.alloc(?BoundCard, nl.models.len);
        @memset(cards, null);
        var nb: NetBuilder = .{ .arena = arena, .b = b, .nl = nl, .rows = rows, .sensors = sensors, .bound_cards = cards };
        for (nl.deck.analyses) |dir| {
            if (dir.kind != .tran) continue;
            const a0 = Value.numberAt(dir.args, 0);
            const a1 = Value.numberAt(dir.args, 1);
            if (a1 orelse a0) |ts| nb.tran_stop = ts;
            // A malformed card (`.tran xyz 1u`) keeps the default step; the
            // query check rejects it after the build.
            nb.tran_step = if (a1 != null) a0 orelse nb.tran_step else nb.tran_stop / 100.0;
            break;
        }
        return nb;
    }

    /// Row of net `v`, allocated on first touch.
    pub fn rowOf(self: *NetBuilder, v: netlist.VertexId) !u32 {
        const row = &self.rows[v.index()];
        if (row.* != 0 or v == netlist.ground) return row.*;
        row.* = try self.b.addNode();
        self.b.node_labels.items[row.*] = self.nl.netName(v);
        return row.*;
    }

    /// Row of net index `net`, or `netlist.none` for a net no device touched
    /// and for `netlist.none` itself.
    pub fn frozenRow(self: *const NetBuilder, net: u32) u32 {
        if (net == netlist.none) return netlist.none;
        if (net == 0) return GROUND;
        const r = self.rows[net];
        return if (r == 0) netlist.none else r;
    }

    /// Whether model card row `row` bound P polarity: its polarity field is
    /// negative once bound (the kind and its flag words, or a module card's
    /// own `type`). False for `netlist.none` and a row no built-in bound.
    pub fn boundPmos(self: *const NetBuilder, row: u32) bool {
        if (row == netlist.none) return false;
        return if (self.bound_cards[row]) |c| c.pmos else false;
    }

    /// Tags every row a subcircuit device touches with its instance, for the
    /// BBD permutation.
    pub fn tagSubcircuitNodes(self: *NetBuilder) !void {
        const nl = &self.nl;
        for (nl.order) |e| {
            const dev = nl.device(e);
            if (dev.subckt_instance == 0) continue;
            for (dev.pins) |pin| {
                const r = self.rows[pin.index()];
                if (r != 0) try self.b.tagNodeInstance(r, dev.subckt_instance);
            }
        }
    }

    /// What the deck keeps of the cards, in frozen rows.
    pub const Published = struct {
        /// Source and `.sp` port tables, copied into the
        /// publish arena.
        bindings: core.QueryBindings,
        /// Branch currents first, then every named node; parallel to
        /// `probe_labels`. Mutable so `.save` can narrow them in place.
        probes: []u32,
        /// `i(card)` and `v(net)` names, parallel to `probes`.
        probe_labels: [][]const u8,
        /// `acExcitation` over the frozen rows: `[re(0..n), im(0..n)]`.
        ac_drive: []const f64,
        /// The first stamped V card's positive node, the `.op` ladder's anchor.
        source_node: u32,
        /// That card's branch row; GROUND when the deck stamps no V card.
        source_branch: u32,
        /// Row of the last net the deck introduces.
        output_node: u32,
        /// `dev_ic` over the frozen rows.
        uic_ic: []const core.Ic,
    };

    /// Maps every row recorded so far through `perm`, the BBD permutation
    /// `Builder.compilePerm` returned (null: none), then copies the deck's
    /// tables into `arena`. Call once, after the freeze: `frozenRow` answers
    /// in frozen rows from then on. `circuit` is the frozen result.
    /// DuplicatePortNumber, UnbalancedPort or MissingPortNumber for an `.sp`
    /// port set `net_publish.portList` refuses.
    pub fn publish(self: *NetBuilder, arena: std.mem.Allocator, circuit: *const Circuit, perm: ?[]const u32) !Published {
        if (perm) |p| for ([_][]u32{
            self.v.items(.branch),       self.v.items(.pos),    self.v.items(.neg),  self.i.items(.pos),  self.i.items(.neg),
            self.br.items(.row),         self.l.items(.branch), self.ac.items(.pos), self.ac.items(.neg), (&self.source_node)[0..1],
            (&self.source_branch)[0..1], self.rows,
        }) |rows| for (rows) |*row| {
            if (row.* < p.len) row.* = p[row.*];
        };
        if (perm) |p| for (self.dev_ic.items) |*ic| {
            if (ic.node < p.len) ic.node = p[ic.node];
        };
        // A port carries its own copy of the card's rows.
        if (perm) |p| for (self.ports.items) |*entry| {
            const port = &entry.port;
            for ([_]*u32{ &port.node, &port.neg, &port.branch, &entry.ref }) |row| {
                if (row.* < p.len) row.* = p[row.*];
            }
        };

        // Probes: branch currents first, then every named node. ngspice gives every
        // MNA branch-current unknown an `i(<card>)` column (V, L, E, H, V-mode B);
        // F, G, S and I-mode B stamp no branch. Branch-first, unlike ngspice.
        // Named nodes and branch rows are disjoint, so circuit.n bounds the total.
        const probe_buf = try arena.alloc(u32, circuit.n);
        const label_buf = try arena.alloc([]const u8, circuit.n);
        var n_probes: u32 = 0;
        for ([_][]const []const u8{ self.v.items(.name), self.l.items(.name), self.br.items(.name) }, [_][]const u32{ self.v.items(.branch), self.l.items(.branch), self.br.items(.row) }) |names, rows| {
            for (names, rows) |name, br| {
                probe_buf[n_probes] = br;
                label_buf[n_probes] = try std.mem.concat(arena, u8, &.{ "i(", name, ")" });
                n_probes += 1;
            }
        }
        for (1..circuit.n) |i| {
            const label = circuit.nodeName(@intCast(i));
            if (label.len != 0) {
                probe_buf[n_probes] = @intCast(i);
                label_buf[n_probes] = try std.mem.concat(arena, u8, &.{ "v(", label, ")" });
                n_probes += 1;
            }
        }

        // The last probe will not do for `output_node`, since the BBD
        // permutation reorders node rows.
        var last_net: u32 = 0;
        for (self.rows, 0..) |row, net| if (row != GROUND) {
            last_net = @intCast(net);
        };

        return .{
            .bindings = .{
                .v_names = try net_cards.copyNames(arena, self.v.items(.name)),
                .i_names = try net_cards.copyNames(arena, self.i.items(.name)),
                .v_branches = try arena.dupe(u32, self.v.items(.branch)),
                .v_pos = try arena.dupe(u32, self.v.items(.pos)),
                .v_neg = try arena.dupe(u32, self.v.items(.neg)),
                .i_pos = try arena.dupe(u32, self.i.items(.pos)),
                .i_neg = try arena.dupe(u32, self.i.items(.neg)),
                .v_distof1 = try arena.dupe([2]f64, self.v.items(.distof1)),
                .v_distof2 = try arena.dupe([2]f64, self.v.items(.distof2)),
                .ports = try net_publish.portList(self, arena),
                .ac_sources = ac: {
                    const out = try arena.alloc(requests.Sens.AcSource, self.ac.len);
                    for (out, 0..) |*row, k| {
                        row.* = self.ac.get(k);
                        // The card name outlives the parse arena, as `copyNames`'s do.
                        row.name = try arena.dupe(u8, row.name);
                    }
                    break :ac out;
                },
            },
            .probes = probe_buf[0..n_probes],
            .probe_labels = label_buf[0..n_probes],
            .ac_drive = try net_publish.acExcitation(self, arena, circuit.n),
            .source_node = self.source_node,
            .source_branch = self.source_branch,
            .output_node = self.frozenRow(last_net),
            .uic_ic = try arena.dupe(core.Ic, self.dev_ic.items),
        };
    }

    /// Adds every card to the Builder, ready for `Builder.compilePerm`:
    /// the built-in ones, a topology check, the subcircuit tags of the BBD
    /// permutation, then the runtime-loaded (.hdl) ones. V and L go first;
    /// F/H/W/K wait until the end so the rows they name exist. Refuses a
    /// card it cannot bind, a loop of V sources alone (VoltageSourceLoop,
    /// NonuniqueOperatingPoint) and a net no element touches
    /// (FloatingNode); records in `topology` what only an operating point
    /// refuses, and a node with no DC path sets `needs_tran_op`. Under a
    /// `reduce` plan its absorbed cards are skipped and its elements stamped
    /// after the cards.
    pub fn build(self: *NetBuilder) !void {
        for ("vlifhwkabcdegjmnopqrstuxyz") |c| for (self.nl.bucket(c)) |e| {
            if (self.reduce) |plan| if (plan.absorbed[e.index()]) continue;
            const dev = self.nl.device(e);
            net_card.addDevice(self, dev) catch |err| return self.failed(dev, err);
        };
        if (self.reduce) |plan| for (0..plan.count()) |k| {
            const dev = plan.view(@intCast(k));
            net_card.addDevice(self, dev) catch |err| return self.failed(dev, err);
        };
        try net_branches.resolveDeferred(self);
        try net_topology.topoCheck(self);
        try self.tagSubcircuitNodes();
        try net_dyn.addDynDevices(self);
    }

    /// Returns `err`, card `dev`'s failure, after logging it with the card
    /// (its flattened name, so the subcircuit path too) and the subject the
    /// error cannot carry (`subject`), so a refusal names what to fix
    /// (#75). `OutOfMemory` names no card. The one diagnostic the card
    /// loops share.
    pub fn failed(self: *const NetBuilder, dev: Device, err: anytype) @TypeOf(err) {
        if (@import("builtin").is_test or err == error.OutOfMemory) return err;
        var buf: [512]u8 = undefined;
        if (subject(self, &buf, dev, err)) |what|
            std.log.err("{s}: {s}: {s}", .{ dev.name, @errorName(err), what })
        else
            std.log.err("{s}: {s}", .{ dev.name, @errorName(err) });
        return err;
    }
};

/// A model card bound once for device type `type`; `model` points at its
/// `D.Model`, and `pmos` is whether its polarity field came out negative.
const BoundCard = struct { type: DeviceType, model: *const anyopaque, pmos: bool };

/// `NetBuilder.memo`'s value: Model row `row`, a `D.Instance` and the
/// `n_u` entries of its collapse map, for the type the key names.
const Memo = struct { row: u32, instance: *const anyopaque, col: []const i32 };

/// The runtime-loaded (.hdl) module a card's first positional names, directly
/// or through its `.model` card's kind (`.model psp103n psp103va ...`).
pub fn loadedType(lib: *const Library, dev: Device) ?DeviceType {
    const name = Value.nameAt(dev.positional, 0) orelse return null;
    return lib.find(name) orelse if (dev.model) |m| lib.find(m.kind) else null;
}

/// Writes a positional card value (`R1 a b 1k`, `F1 ... 2.0`) to `field` on
/// whichever of Model/Instance declares it; `applyKv` covers `name=value`.
/// Checking both keeps the binding if a model moves the parameter. Returns
/// false when neither declares it.
pub fn setParam(comptime D: type, model: *D.Model, instance: *D.Instance, comptime field: []const u8, value: f64) !bool {
    if (comptime @hasField(D.Model, field)) {
        @field(model.*, field) = try castField(@TypeOf(@field(model.*, field)), value);
        markGiven(model, field);
    } else if (comptime @hasField(D.Instance, field)) {
        @field(instance.*, field) = try castField(@TypeOf(@field(instance.*, field)), value);
        markGiven(instance, field);
    } else return false;
    return true;
}

/// What card `dev` failed on with `err`, written to `buf`:
/// `UnresolvedParameter`'s values that are no number (`key=value`, a
/// positional `'value'`, a source's arguments, an unfolded expression as
/// `<expression>`; the model's name is skipped), `UnknownControlSource`'s V
/// card, `KinducUnknownInductor`'s first L card the deck lacks. Null for
/// any other error, or a subject past `buf`.
pub fn subject(self: *const NetBuilder, buf: []u8, dev: Device, err: anyerror) ?[]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    switch (err) {
        error.UnknownControlSource => w.print("no V card '{s}' to sense", .{Value.nameAt(dev.positional, 0) orelse return null}) catch return null,
        error.KinducUnknownInductor => {
            const missing = for (dev.positional[0..@min(2, dev.positional.len)]) |p| {
                if (p == .name and net_branches.lRow(self, p.name) == null) break p.name;
            } else return null;
            w.print("no L card '{s}' to couple", .{missing}) catch return null;
        },
        error.UnresolvedParameter => {
            w.writeAll("not a number:") catch return null;
            for (dev.kv) |item| if (item.value != .num) printValue(&w, item.key, item.value) catch return null;
            const model = if (dev.model) |m| m.name else "";
            for (dev.positional) |p| switch (p) {
                .num => {},
                .name => |n| if (!std.mem.eql(u8, n, model)) printValue(&w, "", p) catch return null,
                .expr => printValue(&w, "", p) catch return null,
                .group => |g| for (g.args()) |arg| if (arg != .num) printValue(&w, "", arg) catch return null,
            };
        },
        error.UnsupportedDevice => if (dev.model) |m|
            w.print("model '{s}' ({s}) is not a device this card can use", .{ m.name, m.kind }) catch return null
        else if (dev.kind == 'n')
            // An N card, or an ESPice-language instance whose master the
            // reader found as neither a subcircuit nor a `.model`.
            w.print("'{s}' is no subcircuit, .model or loaded Verilog-A module", .{Value.nameAt(dev.positional, 0) orelse return null}) catch return null
        else if (std.mem.indexOfScalar(u8, "mqdjz", dev.kind) != null)
            w.writeAll("no .model this card can use: its model name is not defined, or no bin of it holds the card's L and W") catch return null
        else
            w.print("no device has the card letter '{c}'", .{dev.kind}) catch return null,
        else => return null,
    }
    return w.buffered();
}

// ---- private ----

/// ` key=value`, or ` value` for a positional one: a name quoted, an
/// unfolded expression as `<expression>`, a group by its name.
fn printValue(w: *std.Io.Writer, key: []const u8, v: Value) std.Io.Writer.Error!void {
    if (key.len > 0) try w.print(" {s}=", .{key}) else try w.writeByte(' ');
    switch (v) {
        .num => |n| try w.print("{d}", .{n}),
        .name => |n| try w.print("'{s}'", .{n}),
        .expr => try w.writeAll("<expression>"),
        .group => |g| try w.print("{s}(...)", .{g.name()}),
    }
}
