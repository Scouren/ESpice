//! Linear and nonlinear solvers. Imports only `core`; `analysis` is the
//! only module build.zig wires it into. The re-exports below are the module's API;
//! the engines behind `direct` (sparse_lu, tridiag, bbd, order) and
//! `freq_solve` (lane/lu) are reached through those two. `lane/` holds the
//! W-wide CPU lane solves, `kernels/` the std-only bodies shared with the GPU
//! kernel images. The two kernel roots, lu_device.zig and lane_device.zig,
//! stay beside this file: a module may import only files under its root's
//! directory, and their bodies reach sparse_lu, converger and lane/.
//! In: nothing; out: the namespaces below. Cites nothing.
//!
//! Contents:
//! - `pub const direct = @import("direct.zig")`
//! - `pub const lu_kernels = @import("kernels/lu.zig")`
//! - `pub const dense_lu = @import("dense_lu.zig")`
//! - `pub const arnoldi = @import("arnoldi.zig")`
//! - `pub const freq_solve = @import("freq_solve.zig")`
//! - `pub const gmres = @import("gmres.zig")`
//! - `pub const gcrodr = @import("gcrodr.zig")`
//! - `pub const reuse = @import("reuse.zig")`
//! - `pub const converger = @import("converger.zig")`
//! - `pub const confirm = @import("confirm.zig")`
//! - `pub const lanes = @import("lane/lanes.zig")`
//! - `pub const lane_system = @import("lane/system.zig")`
//! - `pub const lane_kernels = @import("kernels/lane.zig")`
//! - `pub const frequency_kernels = @import("kernels/frequency.zig")`
//! - `pub const gmres_lanes = @import("kernels/gmres.zig")`
//! - `pub const periodic_kernels = @import("kernels/periodic.zig")`
pub const direct = @import("direct.zig");
pub const lu_kernels = @import("kernels/lu.zig");
pub const dense_lu = @import("dense_lu.zig");
/// Restarted Arnoldi: the largest eigenvalues of an operator known by its products.
pub const arnoldi = @import("arnoldi.zig");
pub const freq_solve = @import("freq_solve.zig");
pub const gmres = @import("gmres.zig");
pub const gcrodr = @import("gcrodr.zig");
/// Stale-factor GMRES for Newton's linear solves (`ESPICE_SOLVER=reuse`).
pub const reuse = @import("reuse.zig");
pub const converger = @import("converger.zig");
/// Lever C3's confirm step in the Newton loop (`ESPICE_PERF`).
pub const confirm = @import("confirm.zig");
pub const lanes = @import("lane/lanes.zig");
pub const lane_system = @import("lane/system.zig");
pub const lane_kernels = @import("kernels/lane.zig");
pub const frequency_kernels = @import("kernels/frequency.zig");
pub const gmres_lanes = @import("kernels/gmres.zig");
pub const periodic_kernels = @import("kernels/periodic.zig");

test {
    _ = @import("tests.zig");
    // In-file tests of the files the API reaches only through other files.
    _ = @import("sparse_lu.zig");
    _ = @import("sparse_lu_tests.zig");
    _ = @import("lu_runs_tests.zig");
    _ = @import("lu_runs_census_tests.zig");
    _ = @import("lane/lu.zig");
    _ = @import("lane/clu.zig");
    _ = @import("gcrodr.zig");
    _ = @import("lane/lanes.zig");
    _ = @import("lane/solver.zig");
    _ = @import("lane/system.zig");
    _ = @import("lane/void_tests.zig");
    _ = @import("lane/lu_tests.zig");
    _ = @import("lane/clu_tests.zig");
    _ = @import("lane/solver_tests.zig");
    _ = @import("lane/system_tests.zig");
    _ = @import("kernels/lane.zig");
    _ = @import("kernels/frequency.zig");
    _ = @import("kernels/gmres.zig");
    _ = @import("kernels/periodic.zig");
    _ = @import("kernels/lu_lever_tests.zig");
    _ = @import("kernels/lane_oracle_tests.zig");
    _ = @import("kernels/lane_step_tests.zig");
    _ = @import("tridiag.zig");
    _ = @import("order.zig");
    _ = @import("bbd.zig");
    _ = @import("subtree.zig");
    _ = @import("subtree_tests.zig");
    _ = @import("jfnk.zig");
    _ = @import("newton_sys.zig");
    _ = @import("lu_void_tests.zig");
    _ = arnoldi;
}
