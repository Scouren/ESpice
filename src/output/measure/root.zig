//! `.meas` evaluation, ported from ngspice 45 com_measure2.c: a deck's
//! cards and a finished result in, the same event counting, linear
//! interpolation and quadrature, printed in the same lines, out; `Stream`
//! measures the same cards row by row while a transient runs, and
//! `passes` (passes.zig) runs them on the GPU lanes. Aggregation only: the
//! files below never import this one.
//! Cites: ngspice 45 com_measure2.c, measure.c; HSPICE [CR .MEASURE].
//!
//! Contents:
//! - `pub const passes`, `pub const Stream`, `pub const markColumns`, `pub const positiveArea`
//! - `pub const listing`, `pub const card`, `pub const json`

const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
/// The one-sample-at-a-time passes, shared with the GPU lanes.
pub const passes = @import("passes.zig");
pub const Stream = @import("Stream.zig");
pub const markColumns = @import("rule.zig").markColumns;
/// `.meas` listings and statistics in ngspice's print format, and as JSON.
pub const listing = @import("listing.zig");
/// One card evaluated, and every card of a deck over one result.
pub const card = @import("card.zig");
/// `.meas` results, variant rows and f64s as JSON.
pub const json = @import("json.zig");
const Wave = @import("Wave.zig");

/// Area under max(v, 0) over one linear segment; `--emir` (analysis/tran/emir.zig) reads it.
pub const positiveArea = Wave.positiveArea;

comptime {
    // passes.zig imports only std, so it restates the core sentinels.
    assert(passes.unset == core.measure_unset);
    assert(passes.last == core.measure_last);
}

test {
    _ = @import("sci.zig");
    _ = @import("column.zig");
    _ = Wave;
    _ = @import("checks.zig");
    _ = card;
    _ = listing;
    _ = json;
    _ = @import("rule.zig");
    _ = @import("Scan.zig");
    _ = Stream;
    _ = @import("device_scans.zig");
    _ = passes;
}
