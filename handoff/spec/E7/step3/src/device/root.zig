//! The device module's public face: the model catalog, the per-Problem
//! `Library` of device types, the frozen `Circuit` and the runtime-`.hdl`
//! GPU kernels. `abi` is the neutral device ABI; eval.zig implements it.
//! Cites nothing: it only re-exports.
//!
//! Contents:
//! - `pub const abi`
//! - `pub const Builder`
//! - `pub const build`, `pub const Refusal`, `pub const no_model`, `pub const stageRank`
//! - `pub const polarityWrite`
//! - `pub const bsource_tape`
//! - `pub const Circuit`
//! - `pub const hdl_gpu`
//! - `pub const Library`
//! - `pub const DeviceType`
//! - `pub const catalog`
//! - `pub const modelName`
//! - `pub const vtable`
//! - `pub const byName`
//! - `pub const has`
//! - `pub const Builtins`, `pub const Device`, `pub const select`

const build_design = @import("build.zig");
const cat = @import("catalog.zig");
const binder = @import("catalog/binder.zig");

/// The neutral device ABI (abi.zig), shared with every device object.
pub const abi = @import("device_abi");
/// The circuit under construction, which `compilePerm` freezes.
pub const Builder = @import("Builder.zig");
/// The lowering of a behavioural tape to the bsource opcodes.
pub const bsource_tape = @import("bsource_tape.zig");
/// The frozen circuit `Circuit.freeze` builds from the protos.
pub const Circuit = @import("Circuit.zig");
/// Device kernels for runtime `.hdl` models.
pub const hdl_gpu = @import("hdl_gpu.zig");
/// The per-Problem table of device types under dense ids.
pub const Library = @import("Library.zig");
/// The hand-written selection rows and the legacy `.model` type words.
pub const select = @import("select.zig");
/// A dense device-type id into a `Library`.
pub const DeviceType = abi.DeviceType;
/// Binds a `core.Design` and freezes it into a `Circuit` (build.zig).
pub const build = build_design.build;
/// Why `build` refused a design, and where.
pub const Refusal = build_design.Refusal;
/// `Refusal.model` of a refusal at an instance (build.zig).
pub const no_model = build_design.no_model;
/// The write a model card's `type` word makes (catalog/binder.zig).
pub const polarityWrite = binder.polarityWrite;
/// Where `build` stages a batch of a device type (build.zig).
pub const stageRank = build_design.stageRank;
/// Every decl of `models`, in declaration order.
pub const catalog = cat.catalog;
/// Returns the binding name of a device type, or null.
pub const modelName = cat.modelName;
/// Returns a built-in model's vtable from its linked object.
pub const vtable = cat.vtable;
/// The catalog over the built-in models: descriptors and lookups.
pub const Builtins = cat.Builtins;
/// One tag per built-in model, in `models` order.
pub const Device = cat.Device;
/// Returns the device type registered under a name.
pub const byName = cat.byName;
/// Returns whether a model is registered under a name.
pub const has = cat.has;

test {
    _ = cat;
    _ = @import("tests/build.zig");
    _ = @import("bsource_tape_test.zig");
    _ = @import("tests/catalog.zig");
    _ = @import("tests/jacobian_fd.zig");
    _ = Circuit;
    _ = Library;
    _ = @import("loader.zig");
    _ = hdl_gpu;
}
