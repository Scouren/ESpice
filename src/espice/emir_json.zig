//! Completed results' terminal currents in, `--emir`'s `espice-emir/1`
//! documents out (#237): one per variant of the main session and of each
//! variant run, in output order, each instance named by its card and
//! `.model`, each terminal by its port and net.
//! Cites: none.
//!
//! Contents:
//! - `pub fn writeEmirJson(self: *const Problem, out: *std.Io.Writer, deck: []const u8, k: usize) !bool`

const std = @import("std");
const assert = std.debug.assert;
const analysis = @import("analysis");
const core = @import("core");
const frontend = @import("frontend");
const output = @import("output");
const points = @import("points.zig");
const Problem = @import("Problem.zig");
const requests = core.query;
const QueryId = requests.QueryId;
const Session = analysis.session.Session;

/// Writes document `k` and returns true; false, writing nothing, past the
/// last one (`Problem.write_emir_json` documents the contract).
pub fn writeEmirJson(self: *const Problem, out: *std.Io.Writer, deck: []const u8, k: usize) !bool {
    var n: usize = 0;
    for (0..1 + self.runs.len) |s| {
        const session = if (s == 0) &self.session else &self.runs[s - 1].session;
        const outputs = session.outputs.items;
        for (outputs, 0..) |id, j| {
            if (!try emirFirst(session, outputs[0..j], id)) continue;
            if (n == k) {
                try writeEmir(out, deck, &self.library, if (s == 0) &self.prepared else &self.prepared.runs[s - 1], session, id);
                return true;
            }
            n += 1;
        }
    }
    assert(n <= k);
    return false;
}

// ---- private ----

/// Whether `id` is a completed query with terminal currents and the first
/// such of its variant after those in `before`.
// ponytail: quadratic in the outputs; a key set once sweeps reach thousands of points.
fn emirFirst(session: *const Session, before: []const QueryId, id: QueryId) !bool {
    if (!try hasEmir(session, id)) return false;
    const job = try session.query(id);
    for (before) |b| if (try hasEmir(session, b)) {
        const other = try session.query(b);
        if (std.meta.eql(points.variantOf(other), points.variantOf(job)) and std.meta.eql(points.tempOf(other), points.tempOf(job))) return false;
    };
    return true;
}

/// Whether `id` is a completed, kept transient, `.op` or `.dc` that read
/// terminal currents.
fn hasEmir(session: *const Session, id: QueryId) !bool {
    const info = try session.info(id);
    const kinds = info.kind == .tran or info.kind == .op or info.kind == .dc;
    if (!kinds or info.status != .complete or session.released(id)) return false;
    return (try session.result(id)).emir.terminals.len != 0;
}

/// `writeEmirJson`'s document for query `id` of `session`, which runs
/// `prepared`.
fn writeEmir(out: *std.Io.Writer, deck: []const u8, lib: *const frontend.Library, prepared: *const frontend.Prepared, session: *const Session, id: QueryId) !void {
    const e = (try session.result(id)).emir;
    const job = try session.query(id);
    const d = &prepared.deck;
    const ckt = &prepared.circuit;
    try out.writeAll("{\n  \"format\": \"espice-emir/1\",\n  \"deck\": ");
    try std.json.Stringify.encodeJsonString(deck, .{}, out);
    try out.print(",\n  \"analysis\": \"{t}\",\n  \"variant\": ", .{@as(requests.Kind, job)});
    try output.measure.json.writeVariant(out, d.variants, points.variantOf(job), points.tempOf(job));
    try out.writeAll(",\n  \"temp\": ");
    // As the executor picks it: the query's own temperature, else its
    // variant row's (a `.step temp` point), else the deck's.
    const row_temp = if (points.variantOf(job)) |v| d.variants.tempAt(v) else null;
    if (points.tempOf(job) orelse row_temp orelse d.deck_temp) |temp| try output.measure.json.writeNumber(out, temp) else try out.writeAll("null");
    // A static point has no window.
    if (job == .tran) {
        try out.writeAll(",\n  \"window\": [");
        try output.measure.json.writeNumber(out, e.from);
        try out.writeAll(", ");
        try output.measure.json.writeNumber(out, e.to);
        try out.writeAll("]");
    } else try out.writeAll(",\n  \"window\": null");
    try out.writeAll(",\n  \"em_recovery\": ");
    try output.measure.json.writeNumber(out, d.em_recovery);
    // `Wave.emAvg`'s value from the same halves and span; one sample's |i|.
    const span = e.to - e.from;
    inline for (.{ false, true }) |sources| {
        try out.writeAll(if (sources) "\n  ],\n  \"sources\": [" else ",\n  \"terminals\": [");
        var first = true;
        for (e.terminals) |term| {
            const b = ckt.batches[term.batch];
            const t = ckt.batch_types[term.batch];
            // A portnum V's z0, an internal add, is inside its port as in
            // ngspice's vsrc: no entry of its own (`portNet`).
            if (d.card_names.internal(t, term.instance)) continue;
            const source = std.mem.eql(u8, b.type_name, "vsource") or std.mem.eql(u8, b.type_name, "isource");
            if (source != sources) continue;
            try out.writeAll(if (first) "\n    {\"instance\": " else ",\n    {\"instance\": ");
            first = false;
            try std.json.Stringify.encodeJsonString(d.card_names.get(t, term.instance) orelse b.type_name, .{}, out);
            if (!sources) {
                try out.writeAll(", \"model\": ");
                if (d.card_models.get(t, term.instance)) |m| try std.json.Stringify.encodeJsonString(m, .{}, out) else try out.writeAll("null");
            }
            try out.writeAll(", \"terminal\": ");
            const ports = lib.vtable(t).unknown_names;
            if (term.port < ports.len) try std.json.Stringify.encodeJsonString(ports[term.port], .{}, out) else try out.print("\"{d}\"", .{term.port});
            try out.writeAll(", \"net\": ");
            const row = if (sources) portNet(e.terminals, d.card_names, ckt.batch_types, term.row) else term.row;
            try std.json.Stringify.encodeJsonString(if (row == core.GROUND or row >= ckt.n) "0" else ckt.nodeName(row), .{}, out);
            const em_avg = if (span == 0) @abs(term.avg) else (@max(term.pos, term.neg) - d.em_recovery * @min(term.pos, term.neg)) / span;
            for ([_][]const u8{ "avg", "em_avg", "rms", "peak" }, [_]f64{ term.avg, em_avg, term.rms, term.peak }) |key, v| {
                try out.print(", \"{s}\": ", .{key});
                try output.measure.json.writeNumber(out, v);
            }
            try out.writeAll("}");
        }
    }
    try out.writeAll("\n  ]\n}\n");
}

/// The row a source terminal at `row` is written at: a portnum V's inner
/// `<card>#res` node, its z0's n (port 1), reads as that z0's p, the card's
/// n+, so the port is one device between n+ and n- as ngspice's vsrc is,
/// and every net's currents still sum to zero. `row` for any other node.
// ponytail: a scan of the terminals per source entry; index the internal
// adds' rows once a deck has thousands of ports.
fn portNet(terms: []const core.EmirTerminal, names: requests.CardNames, types: []const core.DeviceType, row: u32) u32 {
    for (terms) |inner| {
        if (inner.port != 1 or inner.row != row or !names.internal(types[inner.batch], inner.instance)) continue;
        for (terms) |outer| {
            if (outer.batch == inner.batch and outer.instance == inner.instance and outer.port == 0) return outer.row;
        }
    }
    return row;
}
