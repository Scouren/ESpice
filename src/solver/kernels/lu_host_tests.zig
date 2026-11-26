//! The block harness of the LU kernel tests: every kernel of `lu.zig` run by
//! blocks of several lane threads between real barriers, the schedule a
//! device block runs, where `lu_host.runHost`'s one-lane blocks run a step
//! in order. Test code only.
//! In: one epoch's tables and host buffers. Out: the refactored factors and
//! the solution, as `runHost` leaves them. Cites nothing.
//!
//! Contents:
//! - `pub fn runBlocks(comptime cap: u32, comptime lanes: u32, t: klu.Tab, b: HostBufs, stamp: u32, blocks: u32) !?u32`
//! - `BlockSy`: `pub fn P`, `pub inline fn barrier`, `pause`, `acquire`, `release`

const std = @import("std");
const assert = std.debug.assert;
const klu = @import("lu.zig");
const lu_host = @import("lu_host.zig");
const lu_tile = @import("lu_tile.zig");
const HostBufs = lu_host.HostBufs;
const HostSy = lu_host.HostSy;
const resetTile = lu_host.test_access.resetTile;

/// Lanes of one test block share its scratch and this barrier. A last
/// arriver resets the count, then bumps the generation (release); every
/// lane's earlier stores are visible to every lane leaving the barrier.
const LaneBarrier = struct {
    lanes: u32,
    count: std.atomic.Value(u32) = .init(0),
    gen: std.atomic.Value(u32) = .init(0),

    fn wait(b: *LaneBarrier) void {
        assert(b.lanes > 0);
        const g = b.gen.load(.acquire);
        if (b.count.fetchAdd(1, .acq_rel) + 1 == b.lanes) {
            b.count.store(0, .monotonic);
            b.gen.store(g +% 1, .release);
            return;
        }
        var spins: u32 = 0;
        while (b.gen.load(.acquire) == g) : (spins +%= 1) HostSy.pause(spins);
        assert(b.count.load(.monotonic) < b.lanes);
    }
};

/// The host instance of a block of several lanes, one thread each (tests):
/// `barrier` is the block's `LaneBarrier`, so the lanes of a step run at
/// once, as on the device.
const BlockSy = struct {
    /// This lane thread's block barrier, set before its first kernel call.
    threadlocal var bar: ?*LaneBarrier = null;
    /// A plain many-item pointer, as `HostSy.P`.
    pub fn P(comptime T: type) type {
        return [*]T;
    }
    /// Waits for every lane of the block.
    pub inline fn barrier() void {
        bar.?.wait();
    }
    /// `HostSy.pause`.
    pub inline fn pause(spins: u32) void {
        HostSy.pause(spins);
    }
    /// `HostSy.acquire`.
    pub inline fn acquire(p: *const u32) u32 {
        return HostSy.acquire(p);
    }
    /// `HostSy.release`.
    pub inline fn release(p: *u32, v: u32) void {
        HostSy.release(p, v);
    }
};

/// `runHostCap` with every kernel run by `blocks` blocks of `lanes` lane
/// threads (at most 64 threads), each kernel a launch after the one before:
/// the lanes of one block run a step at once between real barriers, the
/// device's schedule, where `runHost`'s one-lane blocks run it in order.
/// Test harness: a lane that fails to spawn panics, since its block would
/// wait for it forever.
pub fn runBlocks(comptime cap: u32, comptime lanes: u32, t: klu.Tab, b: HostBufs, stamp: u32, blocks: u32) !?u32 {
    if (@import("builtin").single_threaded) return error.SingleThreaded else return BlockRun(cap, lanes).run(t, b, stamp, blocks);
}

// ---- private ----

fn BlockRun(comptime cap: u32, comptime lanes: u32) type {
    return struct {
        const H = klu.Kernels(BlockSy, cap, lanes);
        const Kernel = enum { refactor, tile, lhead, lpanel, upanel, uhead };
        // One block's scratch, what a device block keeps in shared memory.
        const Block = struct {
            bar: LaneBarrier = .{ .lanes = lanes },
            sh: H.Shared = undefined,
            ssh: H.SolveShared = undefined,
            psh: H.PanelShared = undefined,
        };

        fn Lane(comptime which: Kernel) type {
            return struct {
                // Tickets until they run out. The barrier after each ends
                // the block as a device block exits: no lane still reads
                // the old ticket when lane 0 takes the next.
                fn run(blk: *Block, t: klu.Tab, b: HostBufs, stamp: u32, tid: u32) void {
                    BlockSy.bar = &blk.bar;
                    const x = @constCast(b.idx.ptr);
                    const val = b.val.ptr;
                    const sy = b.sync.ptr;
                    // The tiles: every lane thread a worker of its own.
                    if (which == .tile) {
                        const T = lu_tile.Tile(BlockSy);
                        if (t.dmap16 != 0) T.work(u16, t, x, val, @constCast(b.a.ptr), sy, stamp) else T.work(u32, t, x, val, @constCast(b.a.ptr), sy, stamp);
                        return;
                    }
                    while (switch (which) {
                        .refactor => if (t.dmap16 != 0)
                            H.refactor(u16, t, x, val, @constCast(b.a.ptr), sy, stamp, &blk.sh, tid, lanes)
                        else
                            H.refactor(u32, t, x, val, @constCast(b.a.ptr), sy, stamp, &blk.sh, tid, lanes),
                        .lhead => H.lhead(t, x, val, @constCast(b.rhs.ptr), b.y.ptr, sy, stamp, &blk.ssh, tid, lanes),
                        .lpanel => H.lpanel(t, x, val, b.y.ptr, sy, stamp, &blk.psh, tid, lanes),
                        .upanel => H.upanel(t, x, val, b.y.ptr, b.dx.ptr, sy, stamp, &blk.psh, tid, lanes),
                        .uhead => H.uhead(t, x, val, b.y.ptr, b.dx.ptr, sy, stamp, &blk.ssh, tid, lanes),
                        .tile => false,
                    }) blk.bar.wait();
                }
            };
        }

        fn run(t: klu.Tab, b: HostBufs, stamp: u32, blocks: u32) !?u32 {
            assert(blocks >= 1 and blocks * lanes <= 64);
            assert(b.idx.len >= t.n_idx and b.val.len >= t.n_val);
            assert(b.sync.len >= t.syncLen());
            @memset(b.sync[0..klu.sync_header], 0);
            resetTile(t, b.sync);
            const blk = try std.heap.page_allocator.alloc(Block, blocks);
            defer std.heap.page_allocator.free(blk);
            inline for (.{ .refactor, .tile, .lhead, .lpanel, .upanel, .uhead }) |which| {
                for (blk) |*k| k.* = .{};
                var th: [64]std.Thread = undefined;
                var n: usize = 0;
                for (blk) |*k| for (0..lanes) |l| {
                    th[n] = std.Thread.spawn(.{}, Lane(which).run, .{ k, t, b, stamp, @as(u32, @intCast(l)) }) catch @panic("runBlocks: a lane thread failed to spawn");
                    n += 1;
                };
                for (th[0..n]) |h| h.join();
            }
            const f = b.sync[1];
            assert(f <= t.n);
            return if (f == 0) null else t.n - f;
        }
    };
}
