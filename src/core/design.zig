//! `Design`: what the elaborator hands the device module to bind. In:
//! nothing (types only). Out: the nodes, the model rows and, per device
//! type, the instances as columns with their parameter writes by ordinal:
//! numbers in one pair of columns, texts and lists of numbers in their
//! own rows, and the tapes of the values a device computes at run time.
//! Plain rows and ids: no pointer back into the frontend, no device type
//! but its id, no id stored as a number: an instance that names another
//! device holds its `DeviceId` in an id column (`Batch.refs`).
//! Cites: none (the contract between the frontend and the device module).
//!
//! Contents:
//! - `pub const NodeId = enum(u32)`
//! - `pub const ParamId = enum(u16)`
//! - `pub const ModelId = enum(u32)`
//! - `pub const DeviceId = enum(u32)`
//! - `pub const Span = expr.Span`
//! - `pub const Model = struct`
//! - `pub const Batch = struct`, `Batch.count(b: Batch) u32`
//! - `pub const Tape = struct`
//! - `pub const TextWrite = struct`
//! - `pub const ListWrite = struct`
//! - `pub const Design = struct`, `Design.deviceCount(d: Design) u32`

const std = @import("std");
const assert = std.debug.assert;
const intern = @import("intern.zig");
const ids = @import("ids.zig");
const expr = @import("expr.zig");
const Name = intern.Name;
const DeviceType = ids.DeviceType;

/// A node of the design: a row of `Design.node_names`. Row 0 is ground.
/// Range: one per net of the flattened circuit, below 2^32 - 1.
pub const NodeId = enum(u32) { ground = 0, none = std.math.maxInt(u32), _ };

/// A parameter of a device, by its ordinal in that device's descriptor.
/// The device module owns the numbering; nothing else computes one.
/// Range: a descriptor has under 65535 parameters (the largest model,
/// BSIMSOI, has about 1,600).
pub const ParamId = enum(u16) { none = std.math.maxInt(u16), _ };

/// A row of `Design.models`.
pub const ModelId = enum(u32) { none = std.math.maxInt(u32), _ };

/// A device instance of the design: its place over every batch in order,
/// batch 0's instances first, in the order `Design.deviceCount` counts
/// them. An id, stored as one: in `Batch.refs` and in the `a` of a tape's
/// `i` row, never in `Design.value`. Range: one per device instance,
/// below 2^32 - 1.
pub const DeviceId = enum(u32) { none = std.math.maxInt(u32), _ };

/// Rows `start .. start + len` of a table.
pub const Span = expr.Span;

/// One model the devices share: a `.model` statement, or one variant of a
/// subcircuit's own model. Its writes are `Design.param` and `Design.value`
/// rows `writes.start .. writes.start + writes.len`, in the order written;
/// the last write of a parameter wins.
pub const Model = struct {
    name: Name,
    device: DeviceType,
    writes: Span = .{},
};

/// The instances of one device type, as columns: instance `k` is
/// `names[k]`, on model `model[k]`, connected to
/// `pins[k * pins_per ..][0..pins_per]` (`.none` for an optional pin left
/// out), with the writes `Design.param` and `Design.value` rows
/// `first[k] .. first[k + 1]`, naming the devices
/// `refs[k * refs_per ..][0..refs_per]`. `first` has one entry more than
/// `names`. One batch per device type: a cold row, read once per batch.
pub const Batch = struct {
    device: DeviceType,
    /// Pins per instance: the descriptor's shown pins. Range: under 65536.
    pins_per: u16,
    /// Devices each instance names: the binder wires the descriptor's
    /// hidden pins from them (a current-controlled source's sensed voltage
    /// source, a mutual inductance's two inductors), or a voltage source
    /// its port's z0 resistor, `.none` for a source with no port, which
    /// binding numbers with it. Range: 0 to 2.
    refs_per: u8 = 0,
    /// The flattened instance name: the instance path joined by dots.
    names: []const Name = &.{},
    /// The subcircuit instance each device sits in, 0 at the top level.
    owners: []const u32 = &.{},
    model: []const ModelId = &.{},
    pins: []const NodeId = &.{},
    first: []const u32 = &.{},
    refs: []const DeviceId = &.{},

    /// The number of instances. Asserts the columns agree.
    pub fn count(b: Batch) u32 {
        assert(b.model.len == b.names.len and b.owners.len == b.names.len);
        assert(b.pins.len == b.names.len * b.pins_per);
        assert(b.refs.len == b.names.len * b.refs_per);
        assert(b.first.len == b.names.len + 1 or b.names.len == 0);
        return @intCast(b.names.len);
    }
};

/// A value a device computes at run time: parameter `param` of instance
/// `instance` of batch `batch` is the tape `Design.ops` rows
/// `ops.start .. ops.start + ops.len` (a behavioural source's expression).
/// A `v` row's `a` and `b` are `NodeId`s; an `i` row's `a` is a `DeviceId`.
/// `param` is `.none` for a behavioural source's output, the tape the
/// device runs (`device.build` lowers it to the bsource opcodes).
pub const Tape = struct {
    batch: u32,
    instance: u32,
    param: ParamId,
    ops: Span,
};

/// A parameter whose value is text (a data file's path): parameter
/// `param` of model `model`, or, when `model` is `.none`, of instance
/// `instance` of batch `batch`. `text` is interned as written, its case
/// kept. A row owned by a model applies to every instance on that model
/// row; the binder hands it to each such instance, because a device's
/// `prepare` step runs per instance.
pub const TextWrite = struct {
    model: ModelId = .none,
    batch: u32 = 0,
    instance: u32 = 0,
    param: ParamId,
    text: Name,
};

/// A parameter whose value is a list of numbers (a matrix row by row, the
/// points of a piecewise-linear wave as time then value): parameter
/// `param` of model `model`, or, when `model` is `.none`, of instance
/// `instance` of batch `batch`, is `Design.list_values` rows
/// `values.start .. values.start + values.len`, in order. When `param` is
/// an array parameter of the device, element i goes to ordinal
/// `param + i` and a list longer than the array is refused; when it is a
/// host setting, the device's `prepare` step takes the whole list. A row
/// owned by a model applies to every instance on that model row, as a
/// `TextWrite` does.
pub const ListWrite = struct {
    model: ModelId = .none,
    batch: u32 = 0,
    instance: u32 = 0,
    param: ParamId,
    values: Span,
};

/// The flattened circuit, before binding. Every slice lives in the arena
/// the elaborator filled. A `Name` is an id of the deck's
/// `core.InternPool`, which travels beside the design. `text_writes` and
/// `list_writes` are each sorted by owner: the rows of models first, by
/// `model`; then the rows of instances, by `batch`, then `instance`; the
/// rows of one owner in the order written.
pub const Design = struct {
    /// The name of each node; row 0 is ground.
    node_names: []const Name = &.{},
    /// The subcircuit instance each node belongs to, 0 at the top level.
    node_owner: []const u32 = &.{},
    models: []const Model = &.{},
    batches: []const Batch = &.{},
    /// The number writes `Model.writes` and `Batch.first` index, parallel.
    param: []const ParamId = &.{},
    value: []const f64 = &.{},
    text_writes: []const TextWrite = &.{},
    list_writes: []const ListWrite = &.{},
    /// The numbers `ListWrite.values` index.
    list_values: []const f64 = &.{},
    tapes: []const Tape = &.{},
    /// The tape rows and the constant pool `tapes` index.
    ops: []const expr.Op = &.{},
    consts: []const f64 = &.{},
    /// The model reference temperature, °C (`.option tnom`).
    tnom_c: f64 = 27,

    /// The number of device instances over every batch. O(batches).
    pub fn deviceCount(d: Design) u32 {
        assert(d.param.len == d.value.len);
        assert(d.node_owner.len == d.node_names.len);
        var n: u64 = 0;
        for (d.batches) |b| n += b.count();
        assert(n <= std.math.maxInt(u32));
        return @intCast(n);
    }
};

comptime {
    assert(@sizeOf(NodeId) == 4);
    assert(@sizeOf(ParamId) == 2);
    assert(@sizeOf(ModelId) == 4);
    assert(@sizeOf(DeviceId) == 4);
    assert(@sizeOf(Span) == 8);
    assert(@sizeOf(Model) == 16);
    assert(@sizeOf(Tape) == 20);
    assert(@sizeOf(TextWrite) == 20);
    assert(@sizeOf(ListWrite) == 24);
}
