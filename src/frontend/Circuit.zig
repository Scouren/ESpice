//! Stage 4, device half, and the `builder` module's root: `bind`. In: an
//! elaborated `Netlist` and the device library. Out: `Bound`, the frozen
//! `device.Circuit` and the card pass it came from (Zig's Sema).
//! `NetBuilder` maps nets to rows and turns each card into device instances;
//! `device.Builder` accumulates them per `device.Library` type, computes
//! the BBD node permutation and freezes the pattern.
//!
//! Cites ngspice's setup, load and parameter sources (file:line at each use:
//! vsrcload.c, vsrctemp.c, resparam.c, asrcset.c, b4set.c, ...) for what a
//! card means, the HSPICE manuals ([SA], [SI]) for the HSPICE elements, and
//! the Verilog-A LRM (§) for the `$simparam`, `derive` and `$port_connected`
//! hooks the generated models expose.
//!
//! Contents:
//! - `pub const spice`
//! - `pub const NetBuilder`
//! - `pub const rc_reduce`
//! - `pub const test_access`
//! - `pub const Options = struct`
//! - `pub const Bound = struct`
//! - `pub const Builder` (`device.Builder`)
//! - `pub fn bind(lib: *const Library, sim_arena: Allocator, parse_arena: Allocator, nl: *const Netlist, options: Options) !Bound`

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core");
const requests = core.query;
const numerics = core.numerics;
const devices = @import("Circuit/spice.zig");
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

const net_builder = @import("Circuit/net_builder.zig");
const net_cards = @import("Circuit/net_cards.zig");
const net_waves = @import("Circuit/net_waves.zig");
const net_filters = @import("Circuit/net_filters.zig");
const net_tape = @import("Circuit/net_tape.zig");
const net_devices = @import("Circuit/net_devices.zig");
const net_sources = @import("Circuit/net_sources.zig");
const net_passive = @import("Circuit/net_passive.zig");
const net_lines = @import("Circuit/net_lines.zig");
const net_topology = @import("Circuit/net_topology.zig");
const net_dyn = @import("Circuit/net_dyn.zig");
const net_publish = @import("Circuit/net_publish.zig");
const net_card = @import("Circuit/net_card.zig");
const net_branches = @import("Circuit/net_branches.zig");
const reduction = @import("Circuit/rc_reduce.zig");

/// SPICE letter/LEVEL dispatch, re-exported for the frontend tests.
pub const spice = devices;
/// The card pass (net_builder.zig).
pub const NetBuilder = net_builder.NetBuilder;
/// `.option rcreduce`: TICER reduction of the RC networks (rc_reduce.zig).
pub const rc_reduce = reduction;
/// The circuit under construction, which this card pass fills: the device
/// module's (device/Builder.zig).
pub const Builder = device.Builder;

/// Private helpers the frontend tests reach; empty outside tests.
pub const test_access = if (@import("builtin").is_test) .{
    .applySourceWaveform = net_waves.applySourceWaveform,
    .pwlSlot = net_waves.pwlSlot,
    .pwlCapacity = net_waves.pwlCapacity,
    .Wave = net_waves.Wave,
    .bindKv = net_cards.bindKv,
    .ignoredKeys = net_cards.ignoredKeys,
    .checkModelKeys = net_cards.checkModelKeys,
    .ngspiceKey = net_cards.ngspiceKey,
    .ngspice_model_keys = net_cards.ngspice_model_keys,
    .waveKind = net_waves.waveKind,
    .sourceDc = net_cards.sourceDc,
    .sourceAc = net_cards.sourceAc,
    .sourceDisto = net_cards.sourceDisto,
    .sourcePort = net_cards.sourcePort,
    .rootProduct = net_filters.rootProduct,
    .cplVector = net_cards.cplVector,
    .branchRow = net_branches.branchRow,
    .vRow = net_branches.vRow,
    .lRow = net_branches.lRow,
    .indexBranchNames = net_branches.indexBranchNames,
    .subject = net_builder.subject,
    .tagNodeInstance = Builder.tagNodeInstance,
    .computeBbd = Builder.computeBbd,
} else {};

/// The deck's `.options` a model card reads as it is derived, before the
/// pattern freezes (`Builder.nom_temp_c`, `Builder.tol`), and
/// `.option rcreduce`'s plan (`NetBuilder.reduce`), which must outlive
/// `bind`'s call.
pub const Options = struct {
    nom_temp_c: f64 = 27.0,
    tol: numerics.Tolerances = .{},
    reduce: ?*const rc_reduce.Plan = null,
};

/// What `bind` returns: the frozen circuit and the card pass that built it.
pub const Bound = struct {
    /// The frozen topology; the caller releases it (`Circuit.deinit`).
    circuit: Circuit,
    /// The card pass: net rows (`frozenRow`), `publish` and the tables it
    /// gathered. Lives in `bind`'s `parse_arena`.
    nets: *NetBuilder,
    /// One row per card; names in `bind`'s `sim_arena`.
    cards: []requests.CardRef,
    /// The node permutation `NetBuilder.publish` takes.
    perm: ?[]const u32,
};

/// Binds every card of `nl` to its device and freezes the pattern.
/// `parse_arena` holds the construction scratch; `sim_arena` owns the card
/// table and must outlive the result, as must `lib`. A failure releases
/// what it built; the caller releases `Bound.circuit`.
pub fn bind(lib: *const Library, sim_arena: Allocator, parse_arena: Allocator, nl: *const Netlist, options: Options) !Bound {
    const b = try parse_arena.create(Builder);
    b.* = try .init(sim_arena, lib);
    // Nothing fails after the freeze, which consumes the Builder.
    errdefer b.deinit();
    b.nom_temp_c = options.nom_temp_c;
    b.tol = options.tol;
    const nets = try parse_arena.create(NetBuilder);
    nets.* = try .init(parse_arena, b, nl.*);
    nets.reduce = options.reduce;
    try nets.build();

    // The card table outlives the Builder; its names live on the parse arena.
    const cards = try sim_arena.dupe(requests.CardRef, b.cards.items);
    for (cards) |*c| {
        c.name = try sim_arena.dupe(u8, c.name);
    }
    var perm: ?[]const u32 = null;
    const circuit = try b.compilePerm(&perm);
    return .{ .circuit = circuit, .nets = nets, .cards = cards, .perm = perm };
}

// ---- private ----

test {
    // spice.zig lives only in this module; its tests run from here (the S- and W-element fits run under the `wfit` module, src/frontend/fit/).
    _ = devices;
    _ = net_builder;
    _ = net_branches;
    _ = net_card;
    _ = net_publish;
    _ = net_dyn;
    _ = net_topology;
    _ = net_lines;
    _ = net_passive;
    _ = net_sources;
    _ = net_devices;
    _ = net_tape;
    _ = net_filters;
    _ = net_waves;
    _ = net_cards;
    _ = reduction;
}
