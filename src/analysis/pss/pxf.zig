//! Periodic transfer function, the adjoint of PAC: one solve of
//! A(f)^H Y = e_(out, m=0) per frequency gives conj(Y_(i,m)), the transfer
//! from every node i at every sideband m to the output (images, LO
//! feedthrough, conversion gain from every port at once).
//! No outside source beyond pac.zig's.
//!
//! Contents:
//! - `pub const Options = pac.Options`
//! - `pub fn run(ctx: *const root.RunCtx, opts: Options) !root.Result`
//! - `pub fn publish(ctx: *const root.RunCtx, lin: pac.Linearization, opts: Options, comptime card: []const u8, comptime plot: []const u8) !root.Result`
//! - `pub fn result(ctx: *const root.RunCtx, freqs_buf: []const f64, transfer: []const Complex, n_harmonics: u16, plotname: []const u8) !root.Result`

const root = @import("../types.zig");
const pac = @import("pac.zig");
const Complex = pac.Complex;

/// PXF takes PAC's query; `out_node` is the output every transfer reaches.
pub const Options = pac.Options;

/// Contract entry: output at `opts.out_node`. Point-major complex rows
/// (frequency, pxf_h{m}(node) for every sideband then node), (re, im) each.
/// An unconverged PSS says so in the plot name and in a warning rather than
/// failing.
pub fn run(ctx: *const root.RunCtx, opts: Options) !root.Result {
    try ctx.circuit.refuseDigital("pxf");
    const scratch = ctx.scratch_allocator;
    const lin = try pac.settle(ctx.circuit, ctx.x_op, opts, scratch);
    defer lin.deinit(scratch);
    return publish(ctx, lin, opts, "pxf", "Periodic Transfer Function Analysis");
}

/// The adjoint sweep about `lin` and its rows (`result`): the back half
/// `.pxf` shares with `.hbxf`, output at `opts.out_node`. An unconverged
/// `lin` is named in a warning under `card` and by " (PSS not converged)"
/// after `plot`.
pub fn publish(ctx: *const root.RunCtx, lin: pac.Linearization, opts: Options, comptime card: []const u8, comptime plot: []const u8) !root.Result {
    const scratch = ctx.scratch_allocator;
    const n: usize = ctx.circuit.n;
    const freqs = try scratch.alloc(f64, opts.sweep.count());
    defer scratch.free(freqs);
    const transfer = try scratch.alloc(Complex, freqs.len * (2 * @as(usize, opts.n_harmonics) + 1) * n);
    defer scratch.free(transfer);
    const drive = try scratch.alloc(f64, 2 * n);
    defer scratch.free(drive);
    root.outputDrive(drive, opts.out_node, root.GROUND);
    try pac.sweep(true, ctx.circuit, lin, drive, 0, freqs, transfer, opts, scratch);
    if (!lin.converged) @import("std").debug.print("Warning: " ++ card ++ ": shooting did not converge; the transfer is about its last period\n", .{});
    return result(ctx, freqs, transfer, opts.n_harmonics, if (lin.converged) plot else plot ++ " (PSS not converged)");
}

/// PXF's published shape, shared with `.hbxf`: point-major complex rows
/// (frequency, pxf_h{m}(node) for every sideband then node) from
/// `pac.sweep(true, ...)`'s `freqs_buf` and `transfer`, allocated in the
/// results arena `ctx.allocator`.
pub fn result(ctx: *const root.RunCtx, freqs_buf: []const f64, transfer: []const Complex, n_harmonics: u16, plotname: []const u8) !root.Result {
    const a = ctx.allocator;
    const n: usize = ctx.circuit.n;
    const n_freqs = freqs_buf.len;
    const n_sb: usize = 2 * @as(usize, n_harmonics) + 1;
    const n_transfers = n_sb * n;
    const ncols = 1 + n_transfers;
    const names = try a.alloc([]const u8, ncols);
    names[0] = "frequency";
    const n_harm: usize = n_harmonics;
    for (0..n_sb) |sb| {
        const harmonic = @as(i32, @intCast(sb)) - @as(i32, @intCast(n_harm));
        for (0..n) |node| {
            const label = ctx.circuit.nodeName(@intCast(node));
            // Unlabeled rows (branch and internal unknowns) take their row
            // index, so column names stay unique.
            names[1 + sb * n + node] = if (label.len == 0)
                try a.print("pxf_h{d}({d})", .{ harmonic, node })
            else
                try a.print("pxf_h{d}({s})", .{ harmonic, label });
        }
    }

    const data = try a.alloc(f64, n_freqs * ncols * 2);
    for (0..n_freqs) |fi| {
        const row = data[fi * ncols * 2 ..][0 .. ncols * 2];
        row[0] = freqs_buf[fi];
        row[1] = 0;
        for (0..n_transfers) |k| {
            const tfv = transfer[fi * n_transfers + k];
            row[(1 + k) * 2] = tfv.re;
            row[(1 + k) * 2 + 1] = tfv.im;
        }
    }
    return .{
        .plotname = plotname,
        .varnames = names,
        .is_complex = true,
        .npoints = n_freqs,
        .data = data,
    };
}
