//! The golden of binding and planning, and the oracle that compares two
//! input texts for one circuit; tools/nldump.zig is the legacy reader's.
//! In: deck paths. Out: per deck, one row of hashes of four canonical text
//! dumps of what the front end makes of it:
//!   bound   the frozen circuit: nodes, matrix pattern, batches, each
//!           instance's card name, rows and parameters
//!   plan    what the analyses are handed: every `core.Deck` field that is
//!           not the report's (queries, variants, `.ic` rows, tolerances)
//!   report  what the output is handed: title, probes and labels (after
//!           `.save`), measures, stims, `.save` of the operating point,
//!           the `--emir` settings, card names, device variables
//!   rows    the first stage's cards that elaboration may never reach
//!           (prepdump_rows.zig)
//! Each dump is hashed twice: the full text, and the semantic text, which
//! leaves out what depends on how the input was spelled (source text, the
//! log) and holds every name in the path form of flat_name.zig, so a
//! legacy deck and its translation into the ESPice language, or one deck
//! through two readers, compare by it (tools/golden.sh).
//! Cites: none (house tool; compiler-construction rule 9, goldens).
//!
//! Contents:
//! - `pub const std_options: std.Options`
//! - `pub fn main(init: std.process.Init) !void`

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Sha256 = std.crypto.hash.sha2.Sha256;
const core = @import("core");
const frontend = @import("frontend");
const rows = @import("prepdump_rows.zig");
const Markers = @import("prepdump_text.zig").Markers;
const value = @import("prepdump_value.zig");
const Pair = value.Pair;
const Ctx = value.Ctx;
const DumpError = value.DumpError;
const dumpValue = value.dumpValue;
const tf = value.tf;

/// Log lines go into the deck's dumps instead of stderr.
pub const std_options: std.Options = .{ .logFn = captureLog };

/// The dumps, in the order of a row's columns.
const Dump = enum { bound, plan, report, rows };

/// The `core.Deck` fields the output is handed; every other field is the
/// plan's, so a new field is dumped without an edit here.
const report_fields = [_][]const u8{
    "title",        "probes",       "probe_labels", "measures",    "stims",     "save_op", "opvars",
    "opvar_probes", "opvar_labels", "emir_ports",   "em_recovery", "emir_file", "cards",   "card_names",
    "card_models",
};

comptime {
    for (report_fields) |name| assert(@hasField(core.Deck, name));
}

/// The temperatures, in °C, `Temper.eval` is dumped at.
const temper_points = [_]f64{ -40, 27, 125 };

/// What one deck's dumps report beside their text.
const Done = struct { failed: ?anyerror, marks: Markers };

/// What the front end logged for the dump being written.
var logged: std.ArrayList(u8) = .empty;

/// `prepdump [--zig ZIG] [--lang] [--text bound|plan|report|rows [--semantic]] [--fields] DECK...`.
/// One row per deck on stdout, in argument order, tab-separated: the path;
/// `ok` or the front end's `error.Name`; the exemption markers
/// (prepdump_text.zig `Markers`, `-` for none); then the SHA-256 of the
/// full and of the semantic text of the bound, plan, report and rows dumps,
/// eight hashes. `--text` writes that dump's full text instead, after a
/// `== path` line, and with `--semantic` its semantic text. `--fields`
/// prints which dump holds each `core.Deck` field and the class of every
/// field that is not a plain value, and reads no deck. `--zig` names the
/// compiler a deck's `.hdl` models build with; without it, `zig` on PATH.
/// `--lang` reads each DECK in the ESPice language through the reader and
/// the elaborator (`frontend.prepareLanguage`) instead of the legacy path;
/// its `rows` dump is then the legacy reader's error.
/// Run it from the build root, where the `.hdl` loader finds its sources.
/// Fails on a bad argument, an unwritable stdout or out of memory, never
/// on a deck: a deck's error is part of its dumps.
pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var args = init.minimal.args.iterate();
    _ = args.skip();
    var decks: std.ArrayList([]const u8) = .empty;
    var zig: ?[]const u8 = null;
    var text: ?Dump = null;
    var semantic = false;
    var fields = false;
    var lang = false;
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--zig")) {
            zig = args.next() orelse return error.MissingValue;
        } else if (std.mem.eql(u8, arg, "--text")) {
            text = std.meta.stringToEnum(Dump, args.next() orelse return error.MissingValue) orelse return error.UnknownDump;
        } else if (std.mem.eql(u8, arg, "--semantic")) {
            semantic = true;
        } else if (std.mem.eql(u8, arg, "--fields")) {
            fields = true;
        } else if (std.mem.eql(u8, arg, "--lang")) {
            lang = true;
        } else if (std.mem.startsWith(u8, arg, "--")) {
            return error.UnknownOption;
        } else try decks.append(init.arena.allocator(), arg);
    }
    var out_buf: [1 << 16]u8 = undefined;
    var stdout: Io.File.Writer = .initStreaming(.stdout(), io, &out_buf);
    const out = &stdout.interface;
    if (fields) {
        try printFields(out);
        return out.flush();
    }
    if (decks.items.len == 0) return error.MissingDeck;
    if (semantic and text == null) return error.SemanticNeedsText;
    var cwd_buf: [Io.Dir.max_path_bytes + 1]u8 = undefined;
    const cwd_len = try std.process.currentPath(io, cwd_buf[0..Io.Dir.max_path_bytes]);
    cwd_buf[cwd_len] = '/';
    const cwd = cwd_buf[0 .. cwd_len + 1];

    const n_dumps = @typeInfo(Dump).@"enum".field_names.len;
    for (decks.items) |path| {
        // Two hashers per dump: its full text, then its semantic text.
        var bufs: [2 * n_dumps][1 << 12]u8 = undefined;
        var hashers: [2 * n_dumps]Io.Writer.Hashing(Sha256) = undefined;
        for (&hashers, &bufs) |*h, *b| h.* = .init(b);
        var pairs: [n_dumps]Pair = undefined;
        for (&pairs, 0..) |*p, d| p.* = if (text) |t| .{
            .full = if (d == @backingInt(t) and !semantic) out else null,
            .sem = if (d == @backingInt(t) and semantic) out else null,
        } else .{ .full = &hashers[2 * d].writer, .sem = &hashers[2 * d + 1].writer };
        if (text != null) try out.print("== {s}\n", .{path});
        const done = try dumpDeck(io, zig, cwd, path, lang, pairs);
        if (text == null) {
            try out.print("{s}\t", .{path});
            if (done.failed) |err| try out.print("error.{s}\t", .{@errorName(err)}) else try out.writeAll("ok\t");
            try done.marks.write(out);
            for (&hashers) |*h| {
                try h.writer.flush();
                try out.print("\t{s}", .{&std.fmt.bytesToHex(h.hasher.finalResult(), .lower)});
            }
            try out.writeByte('\n');
        }
        // One write per row: the rows of concurrent runs never interleave.
        try out.flush();
    }
}

// ---- private ----

/// Writes the deck at `path`'s four dumps to `pairs` (indexed by `Dump`):
/// the rows of the first stage, then the front end run as `Problem.init`
/// runs it, the language path's when `lang`. Each dump ends in the error that stopped it, when one did, and
/// its full text in the log lines of its stage. Returns the front end's
/// error, or null, and the deck's markers. Fails with the writer's error,
/// and with `OutOfMemory`, which is this run's failure and no deck's.
fn dumpDeck(io: Io, zig: ?[]const u8, cwd: []const u8, path: []const u8, lang: bool, pairs: [@typeInfo(Dump).@"enum".field_names.len]Pair) !Done {
    var sim: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer sim.deinit();
    var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer scratch.deinit();
    var done: Done = .{ .failed = null, .marks = .{} };

    logged.clearRetainingCapacity();
    const row_pair = pairs[@backingInt(Dump.rows)];
    if (rows.dumpRows(io, scratch.allocator(), path, row_pair.full, row_pair.sem)) |marks| {
        done.marks = marks;
        try trailer(row_pair, cwd, null);
    } else |err| {
        if (err == error.OutOfMemory) return err;
        try trailer(row_pair, cwd, err);
    }

    logged.clearRetainingCapacity();
    var lib = try frontend.Library.init(core.gpa);
    defer lib.deinit();
    lib.toolchain.zig = zig;
    const built = [_]Dump{ .bound, .plan, .report };
    if (frontEnd(io, &lib, sim.allocator(), scratch.allocator(), path, lang)) |prepared_value| {
        var prepared = prepared_value;
        defer prepared.deinit();
        const ctx: Ctx = .{ .cwd = cwd, .types = lib.names.items, .scratch = scratch.allocator() };
        try dumpBound(pairs[@backingInt(Dump.bound)], ctx, &prepared, "main");
        try dumpPlan(pairs[@backingInt(Dump.plan)], ctx, &prepared, "main");
        try dumpReport(pairs[@backingInt(Dump.report)], ctx, &prepared, "main");
    } else |err| {
        if (err == error.OutOfMemory) return err;
        done.failed = err;
    }
    for (built) |d| try trailer(pairs[@backingInt(d)], cwd, done.failed);
    return done;
}

/// How every dump ends: the error that stopped it in both texts, then the
/// log lines of its stage in the full text alone (they quote the source).
fn trailer(p: Pair, cwd: []const u8, failed: ?anyerror) Io.Writer.Error!void {
    if (failed) |err| try p.print("error.{s}\n", .{@errorName(err)});
    const w = p.full orelse return;
    try w.writeAll("log:\n");
    try value.writeText(w, cwd, logged.items, .raw);
}

/// `Problem.init`'s front end: the source and its parse, the `.hdl`
/// models, then the build; when `lang`, `Options.language`'s. `sim` owns
/// what the result publishes and `scratch` what it borrows; both must
/// outlive it, as must `lib`. Caller releases the result's circuits with
/// `Prepared.deinit`.
fn frontEnd(io: Io, lib: *frontend.Library, sim: Allocator, scratch: Allocator, path: []const u8, lang: bool) !frontend.Prepared {
    var diags: []const core.Diag = &.{};
    if (lang) return frontend.prepareLanguage(io, lib, sim, scratch, .{ .file = path }, &diags);
    const nl = try frontend.prepare(io, scratch, .{ .file = path }, &.{});
    try frontend.loadModels(io, lib, scratch, nl, path, &.{});
    return frontend.build(lib, sim, scratch, nl);
}

/// The bound circuit of run `id` and of each run nested in it: the
/// circuit's facts, one line per node, the matrix pattern, then per batch
/// its facts, one line per instance (card name, rows) and one line per
/// parameter (name, f64 bits). Instances are in frozen order, the order
/// every tape and stamp reads; a ground row prints as `n`. The two texts
/// differ in the node and card names alone.
fn dumpBound(p: Pair, ctx: Ctx, prepared: *const frontend.Prepared, id: []const u8) DumpError!void {
    const c = &prepared.circuit;
    try p.print("run {s}:\n", .{id});
    try p.print("circuit n={d} nnz={d} has_charge={c} has_state_q={c} linear={c} needs_tran_op={c} vpi={c}\n", .{
        c.n, c.nnz, tf(c.has_charge), tf(c.has_state_q), tf(c.linear), tf(c.needs_tran_op), tf(c.vpi != null),
    });
    for (c.current_row, 0..) |current, i| {
        try p.print("node {d} {c} ", .{ i, @as(u8, if (current) 'i' else 'v') });
        try value.writeName(p, ctx, .node, c.nodeName(@intCast(i)));
        try p.all("\n");
    }
    inline for (.{ "col_ptr", "row_idx", "diag_slots", "ac_dyn_slots", "param_starts", "bbd" }) |name| {
        try p.all(name ++ "=");
        try dumpValue(p, ctx, @TypeOf(@field(prepared.circuit, name)), @field(prepared.circuit, name), .value);
        try p.all("\n");
    }
    for (c.batches, c.batch_types, 0..) |b, t, k| {
        const type_name = ctx.typeName(t);
        const layout = if (b.hooks.param_layout) |get| try get(b.ctx).unwrap() else null;
        try p.print("batch {d} {s} count={d} n_u={d} has_charge={c} has_const_jacobian={c} digital={c} fields={d}\n", .{
            k, type_name, b.count, b.n_u, tf(b.has_charge), tf(b.has_const_jacobian), tf(b.digital), if (layout) |l| l.fields.len else 0,
        });
        const tape = b.hooks.scatter_tapes(b.ctx).rows;
        assert(tape.len == @as(usize, b.count) * b.n_u);
        if (layout) |l| assert(l.count == b.count);
        for (0..b.count) |i| {
            try p.print("{s}[{d}] ", .{ type_name, i });
            try value.writeName(p, ctx, .device, prepared.deck.card_names.get(t, @intCast(i)) orelse "");
            try p.all(" rows=");
            try dumpValue(p, ctx, []const u32, tape[i * b.n_u ..][0..b.n_u], .value);
            try p.all("\n");
            // Parameter `ord` is field `ord / count` of instance `ord % count`.
            if (layout) |l| for (l.fields, 0..) |f, fi| {
                const bits: u64 = @bitCast(l.ptr(@intCast(fi * b.count + i)).*);
                try p.print("{s}[{d}].{s}={x}\n", .{ type_name, i, f.name, bits });
            };
        }
    }
    // At most two levels deep (`Jobs.buildRun`), so the id fits.
    var id_buf: [64]u8 = undefined;
    for (prepared.runs, 0..) |*run, k| try dumpBound(p, ctx, run, std.fmt.bufPrint(&id_buf, "{s}.{d}", .{ id, k }) catch unreachable);
}

/// The plan of run `id` and of each run nested in it: every `core.Deck`
/// field that is not the report's (`deckFields`); `Temper.eval`'s values
/// at `temper_points`; then what `Prepared` holds beside the deck, the
/// planners inside it aside.
fn dumpPlan(p: Pair, ctx: Ctx, prepared: *const frontend.Prepared, id: []const u8) DumpError!void {
    try p.print("run {s}:\n", .{id});
    try deckFields(p, ctx, &prepared.deck, .plan);
    // `temper=` shows `eval` as `fn`: its values say what it computes.
    if (prepared.deck.temper) |t| for (0..t.count()) |k| {
        try p.print("temper.eval[{d}]=", .{k});
        for (temper_points) |temp_c| try p.print("{x},", .{@as(u64, @bitCast(try t.eval(t.ctx, @intCast(k), temp_c)))});
        try p.all("\n");
    };
    try p.print("tuning={c}\n", .{tf(prepared.tuning != null)});
    try p.all("sss=");
    try dumpValue(p, ctx, @TypeOf(prepared.sss), prepared.sss, .value);
    try p.all("\n");
    if (prepared.tuner) |t| {
        try p.print("tuner.card={d}\ntuner.bases={d}\n", .{ t.card, t.bases.len });
        inline for (.{ "names", "initial", "results", "method", "options" }) |name| {
            try p.all("tuner." ++ name ++ "=");
            try dumpValue(p, ctx, @TypeOf(@field(t, name)), @field(t, name), .value);
            try p.all("\n");
        }
    } else try p.all("tuner=null\n");
    if (prepared.wcd) |x| {
        try p.print("wcd.stepped={c}\nwcd.bases={d}\nwcd.labels=", .{ tf(x.stepped), x.bases.len });
        // `<card>@<param>` or `<model>@<param>`.
        try dumpValue(p, ctx, @TypeOf(x.labels), x.labels, .vector);
        try p.all("\n");
    } else try p.all("wcd=null\n");
    // At most two levels deep (`Jobs.buildRun`), so the id fits.
    var id_buf: [64]u8 = undefined;
    for (prepared.runs, 0..) |*run, k| try dumpPlan(p, ctx, run, std.fmt.bufPrint(&id_buf, "{s}.{d}", .{ id, k }) catch unreachable);
}

/// The report of run `id` and of each run nested in it: the `core.Deck`
/// fields named in `report_fields`.
fn dumpReport(p: Pair, ctx: Ctx, prepared: *const frontend.Prepared, id: []const u8) DumpError!void {
    try p.print("run {s}:\n", .{id});
    try deckFields(p, ctx, &prepared.deck, .report);
    // At most two levels deep (`Jobs.buildRun`), so the id fits.
    var id_buf: [64]u8 = undefined;
    for (prepared.runs, 0..) |*run, k| try dumpReport(p, ctx, run, std.fmt.bufPrint(&id_buf, "{s}.{d}", .{ id, k }) catch unreachable);
}

/// The fields of `deck` that belong to dump `which` (`.plan` or
/// `.report`), in declaration order, by reflection, each on a line of its
/// own as `<field>=<value>`; a slice of structs or unions as
/// `<field>.len=<n>` and one `<field>[<i>]=<row>` line per row. A field
/// whose class is `text` goes to the full text alone.
fn deckFields(p: Pair, ctx: Ctx, deck: *const core.Deck, comptime which: Dump) DumpError!void {
    comptime assert(which == .plan or which == .report);
    const info = @typeInfo(core.Deck).@"struct";
    inline for (info.field_names, info.field_types) |name, F| {
        if (comptime inReport(name) == (which == .report)) {
            const class = comptime value.classOf(core.Deck, name);
            const q = if (class == .text) p.fullOnly() else p;
            const v = @field(deck, name);
            if (comptime isRows(F)) {
                try q.print(name ++ ".len={d}\n", .{v.len});
                for (v, 0..) |row, i| {
                    try q.print(name ++ "[{d}]=", .{i});
                    try dumpValue(q, ctx, @TypeOf(row), row, class);
                    try q.all("\n");
                }
            } else {
                try q.all(name ++ "=");
                try dumpValue(q, ctx, F, v, class);
                try q.all("\n");
            }
        }
    }
}

/// Whether the report dump holds `core.Deck` field `name`.
fn inReport(comptime name: []const u8) bool {
    @setEvalBranchQuota(100_000);
    for (report_fields) |f| if (std.mem.eql(u8, f, name)) return true;
    return false;
}

/// Whether `T` is a slice of structs or unions, which `deckFields` prints
/// one row per line.
fn isRows(comptime T: type) bool {
    const info = @typeInfo(T);
    if (info != .pointer or info.pointer.size != .slice) return false;
    return switch (@typeInfo(info.pointer.child)) {
        .@"struct", .@"union" => true,
        else => false,
    };
}

/// `--fields`: one line `plan<TAB>field` or `report<TAB>field` per
/// `core.Deck` field, in declaration order, then one line
/// `<class><TAB><type>.<field>` per row of `value.field_classes`.
fn printFields(w: *Io.Writer) Io.Writer.Error!void {
    inline for (@typeInfo(core.Deck).@"struct".field_names) |name| {
        try w.writeAll((if (comptime inReport(name)) "report\t" else "plan\t") ++ name ++ "\n");
    }
    inline for (value.field_classes) |row| {
        try w.writeAll(@tagName(@as(value.Class, row[2])) ++ "\t" ++ @typeName(row[0]) ++ "." ++ row[1] ++ "\n");
    }
}

fn captureLog(comptime level: std.log.Level, comptime scope: @TypeOf(.enum_literal), comptime format: []const u8, args: anytype) void {
    _ = scope;
    const line = std.fmt.allocPrint(std.heap.page_allocator, comptime level.asText() ++ ": " ++ format ++ "\n", args) catch return;
    defer std.heap.page_allocator.free(line);
    logged.appendSlice(std.heap.page_allocator, line) catch {};
}
