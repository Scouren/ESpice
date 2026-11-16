//! Waveform writers: plots in, files and `.meas` listings out. Every format
//! is an `encode(w, plot)` onto a `std.Io.Writer`; write.zig validates,
//! encodes and atomically replaces the file, and `Session` publishes whole
//! plots in order. Aggregation only: leaves import plot.zig, never this file.
//! Cites: none (each writer cites its format).
//!
//! Contents:
//! - `pub const Session`, `pub const Selection`, `pub const Format`, `pub const Result`, `pub const Plot`
//! - `pub const validateQuery`, `pub const parseFormat`, `pub const write`
//! - `pub const measure`

/// `.meas` evaluation, listings and JSON: `measure.listing`, `measure.card`, `measure.json`.
pub const measure = @import("measure");
pub const Session = @import("session.zig").Session;
/// Validates, encodes and atomically replaces one file with one plot.
pub const write = @import("write.zig").write;
const plots = @import("plot.zig");

pub const Selection = plots.Selection;
pub const Format = plots.Format;
pub const Result = plots.Result;
pub const Plot = plots.Plot;
pub const validateQuery = plots.validateQuery;
/// The `Format` a user-facing format name or alias names; null for an unknown one.
pub const parseFormat = plots.parseFormat;

test {
    _ = plots;
    _ = @import("write.zig");
    _ = @import("session.zig");
    _ = @import("rawfile.zig");
    _ = @import("ascii_raw.zig");
    _ = @import("csv.zig");
    _ = @import("spice_print.zig");
    _ = @import("touchstone.zig");
    _ = @import("citifile.zig");
    _ = @import("psf.zig");
    _ = @import("sst2.zig");
    _ = @import("fsdb.zig");
}
