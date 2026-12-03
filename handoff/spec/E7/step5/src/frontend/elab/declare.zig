//! What a deck declares at its top level. In: a deck read with no error
//! (`esp/root.zig` `parse`). Out: `Declared`: the kept top-level
//! statements in include order (an `.include`d file in place, the section
//! a `.lib` selects in place, the kept arm of each `.if` chain in place),
//! the statement that defines each master and each function, the
//! `.global` nets, the title, the global scope (`globals.zig`) with
//! every parameter settled, the `.option` statements folded into one
//! `Options`, and one `core.Diag` row per problem. Files, sections and
//! arms are frames of one explicit stack: nothing here recurses. The
//! deck is walked twice: first for the parameters and functions outside
//! every `.if` chain, which a condition reads wherever they stand, and
//! for the names an arm defines, which no condition may read; then in
//! full.
//! Cites: docs/using/language.md "Structure", "Files", "Options"; the
//! option ranges and the `maxord` rule of
//! src/frontend/Jobs/analysis_options.zig (ngspice cktsopt.c,
//! dctran.c:900), which this replaces.
//!
//! Contents:
//! - `pub const include_depth_max`
//! - `pub const Options = struct`
//! - `pub const Declared = struct`
//! - `pub fn declare(arena: Allocator, deck: *const Deck) Allocator.Error!Declared`

const std = @import("std");
const core = @import("core");
const lexer = @import("../esp/lexer.zig");
const rows = @import("../esp/rows.zig");
const schema = @import("../esp/schema.zig");
const statements = @import("../esp/statements.zig");
const globals = @import("globals.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const FileId = core.diag.FileId;
const Deck = rows.Deck;

/// An `.include` or `.lib` nests at most this many levels below the deck.
/// The statement that would open one more is `include_too_deep`; so is
/// one that opens a file or section still open above it (a loop).
pub const include_depth_max = 32;

/// What the kept `.option` statements say, a key given again replacing
/// its earlier value. A key no statement gives has its default of
/// docs/using/language.md "Options".
pub const Options = struct {
    /// `reltol abstol vntol chgtol gmin itl1 itl2 itl4 dv trtol`, `temp`
    /// and `method`; the method is `backward_euler` when the last
    /// `maxord` given is 1.
    defaults: core.plan.Defaults = .{},
    /// `tnom`, °C.
    tnom_c: f64 = 27,
    em_recovery: f64 = 1,
    /// `emirfile`, its escapes read; null when not given.
    emir_file: ?[]const u8 = null,
    soa: bool = false,
    /// `maxwarns`.
    max_warns: u32 = 5,
    /// `scale`, the factor on a MOSFET's geometry; `wnflag`, whether its
    /// bin reads its width per finger (any whole number but 0).
    scale: f64 = 1,
    wnflag: bool = false,
};

/// What `declare` returns. Every slice is the arena's. A name indexes
/// `master`, `func` and `global` by its id: each has one entry per name
/// of `Deck.names`.
pub const Declared = struct {
    /// The kept top-level statements, rows of `Deck.stmts`, in include
    /// order: every statement but `.include`, `.lib`, `.section`, `.if`,
    /// `.elseif` and `.else`, which the walk follows. A block owner
    /// (`.subckt`, `.alter`) is one row and its block is not entered. A
    /// statement of a file read twice is here twice.
    order: []const u32 = &.{},
    /// The file each row of `order` stands in, parallel to it.
    order_file: []const FileId = &.{},
    /// The `.subckt` or `.model` statement that defines the name as a
    /// master; `rows.none` for a name that is none.
    master: []const u32 = &.{},
    /// The `.func` statement that defines the name; `rows.none` for none.
    func: []const u32 = &.{},
    /// Whether the name is a `.global` net.
    global: []const bool = &.{},
    /// The `.title` text, its escapes read; "" without one.
    title: []const u8 = "",
    options: Options = .{},
    /// The global scope: the last kept top-level definition of every
    /// parameter, each settled (`globals.Scope.state`).
    scope: globals.Scope,
    /// Every problem: the walk's in the order it met them, then the
    /// parameters' and the options' in statement order.
    diags: []const core.Diag = &.{},
};

/// The most frames the walk holds: per level, the file or section and
/// every block the reader lets nest in it.
const frames_max = (include_depth_max + 1) * (statements.block_depth_max + 1);

/// A run of sibling statements being walked: a file, a section or an
/// arm. 20 bytes; at most `frames_max` rows.
const Frame = struct {
    /// Its first statement: with `file`, what it is.
    first: u32,
    /// The next statement to visit, and one past the last.
    at: u32,
    end: u32,
    file: FileId,
    /// Include levels below the deck. Range: 0 to `include_depth_max`.
    depth: u8,
    /// An arm of the `.if` chain being read at this level was kept.
    taken: bool = false,
    /// The first walk: these statements stand inside an `.if` arm.
    armed: bool = false,
};

/// A statement and the file it stands in: where a row is reported.
const At = struct { stmt: u32, file: FileId };

/// The values a numeric option takes: `lo` to `hi`, `lo` itself refused
/// when `open`; `whole` rounds to the nearest whole number first.
const Range = struct { lo: f64 = 0, hi: f64 = std.math.inf(f64), open: bool = false, whole: bool = false };

const positive: Range = .{ .open = true };
const iterations: Range = .{ .lo = 1, .hi = std.math.maxInt(u16), .whole = true };
const celsius: Range = .{ .lo = -273.15, .open = true };

/// The walk's state: the tables `declare` returns, while they grow.
const Walk = struct {
    arena: Allocator,
    deck: *const Deck,
    master: []u32,
    func: []u32,
    global: []bool,
    stack: std.ArrayList(Frame) = .empty,
    order: std.ArrayList(u32) = .empty,
    order_file: std.ArrayList(FileId) = .empty,
    diags: std.ArrayList(core.Diag) = .empty,
    title: []const u8 = "",
    options: Options = .{},
    /// The last `maxord` given, rounded.
    maxord: ?f64 = null,
    /// The first walk: only `.param` and `.func` are read, every arm of
    /// every `.if` chain is entered, and no row is reported.
    scan: bool = true,
    /// The scope a condition reads: what the first walk defined outside
    /// every `.if` chain, and barred, what an arm defines.
    u: globals.Scope,
    /// The scope everything else reads: what the second walk kept.
    f: globals.Scope,
    /// Per name: the `.func` statement the first walk met last outside
    /// every `.if` chain; `globals.barred` for one an arm defines.
    func_u: []u32,

    /// Walks the deck from its own file until every frame is closed.
    fn walk(w: *Walk) Allocator.Error!void {
        assert(w.stack.items.len == 0);
        const first = w.deck.files.items(.first)[0];
        w.stack.appendAssumeCapacity(.{ .first = first, .at = first, .end = w.deck.files.items(.end)[0], .file = .top, .depth = 0 });
        // Bound: a pass closes a frame or steps one frame over one statement,
        // and no file or section is open twice at once, so the stack stays
        // within `frames_max` and every frame ends.
        while (w.stack.items.len > 0) {
            assert(w.stack.items.len <= frames_max);
            try w.step();
        }
    }

    /// Visits the next statement of the innermost frame, or closes the
    /// frame when it has none left.
    fn step(w: *Walk) Allocator.Error!void {
        const deck = w.deck;
        assert(w.stack.items.len > 0);
        const top = &w.stack.items[w.stack.items.len - 1];
        if (top.at == top.end) {
            _ = w.stack.pop();
            return;
        }
        assert(top.at < top.end);
        const at: At = .{ .stmt = top.at, .file = top.file };
        const s = at.stmt;
        top.at = deck.stmts.items(.end)[s];
        assert(top.at > s);
        const kind = deck.stmts.items(.kind)[s];
        if (w.scan) {
            // Walk 1 enters every arm, kept or not: what an arm defines,
            // no condition may read.
            if (kind == rows.Kind.of(.@"if") or kind == rows.Kind.of(.elseif) or kind == rows.Kind.of(.@"else")) w.stack.appendAssumeCapacity(.{ .first = s + 1, .at = s + 1, .end = top.at, .file = top.file, .depth = top.depth, .armed = true });
            if (kind == rows.Kind.of(.param)) w.u.define(s, if (top.armed) .arm else .outside);
            if (kind == rows.Kind.of(.func)) {
                const slot = &w.func_u[@backingInt(deck.row(.func, s).def.name)];
                if (top.armed) slot.* = globals.barred else if (slot.* != globals.barred) slot.* = s;
            }
            if (kind == rows.Kind.of(.include) or kind == rows.Kind.of(.lib)) try w.enter(kind.directive().?, at, top.depth);
            return;
        }
        if (kind.directive()) |d| switch (d) {
            .@"if", .elseif, .@"else" => {
                if (d == .@"if") top.taken = false;
                if (top.taken) return;
                const cond: ?u32 = if (d == .@"if") deck.row(.@"if", s).cond.v else if (d == .elseif) deck.row(.elseif, s).cond.v else null;
                top.taken = if (cond) |bits| (try w.constant(&w.u, bits, at) orelse 0) != 0 else true;
                if (top.taken) w.stack.appendAssumeCapacity(.{ .first = s + 1, .at = s + 1, .end = top.at, .file = top.file, .depth = top.depth });
                return;
            },
            .section => return, // read only through the `.lib` that selects it
            .include, .lib => return w.enter(d, at, top.depth),
            .subckt => try w.define(w.master, deck.row(.subckt, s).name.n, at),
            .model => try w.define(w.master, deck.row(.model, s).name.n, at),
            .func => try w.define(w.func, deck.row(.func, s).def.name, at),
            .param => w.f.define(s, .outside),
            .global => {
                const nodes = deck.row(.global, s).nodes;
                for (0..nodes.len) |i| w.global[@backingInt(deck.item(@TypeOf(nodes), nodes, @intCast(i)).n)] = true;
            },
            .title => w.title = try w.arena.dupe(u8, try lexer.unescape(w.arena, deck.text(at.file, deck.row(.title, s).text))),
            else => {}, // else: a statement a later walk reads from `order`
        };
        try w.order.append(w.arena, s);
        try w.order_file.append(w.arena, at.file);
    }

    /// Opens what `.include` or `.lib` statement `at` reads, one level
    /// deeper: the file, or the section of it the `.lib` names. One row
    /// and nothing opened for a section the file does not define, past
    /// `include_depth_max`, and for a file or section still open.
    fn enter(w: *Walk, d: schema.Directive, at: At, depth: u8) Allocator.Error!void {
        const deck = w.deck;
        assert(d == .include or d == .lib);
        // ponytail: one scan of the include column per include statement,
        // O(includes^2) a deck; a lower bound over the ascending `stmt`
        // column when a deck names over 10,000 files.
        const file = deck.includes.items(.file)[std.mem.findScalar(u32, deck.includes.items(.stmt), at.stmt).?];
        assert(file != .none);
        var first = deck.files.items(.first)[@backingInt(file)];
        var end = deck.files.items(.end)[@backingInt(file)];
        if (d == .lib) {
            const want = deck.row(.lib, at.stmt).section.n;
            const sec = try w.section(file, first, end, want) orelse return w.report(.section_not_found, at, @backingInt(want));
            first = sec + 1;
            end = deck.stmts.items(.end)[sec];
        }
        var refused = depth == include_depth_max;
        for (w.stack.items) |f| refused = refused or (f.first == first and f.file == file);
        if (refused) return w.report(.include_too_deep, at, 0);
        w.stack.appendAssumeCapacity(.{ .first = first, .at = first, .end = end, .file = file, .depth = depth + 1, .armed = w.stack.items[w.stack.items.len - 1].armed });
    }

    /// The first `.section` named `want` among the sibling statements
    /// `first .. end` of `file`; null when there is none. Each later one
    /// of that name is one `duplicate_section` row.
    fn section(w: *Walk, file: FileId, first: u32, end: u32, want: core.Name) Allocator.Error!?u32 {
        const deck = w.deck;
        assert(first <= end);
        assert(end <= deck.stmts.len);
        var found: ?u32 = null;
        var s = first;
        // Bound: `s` moves to its next sibling, a later row, every pass.
        while (s < end) : (s = deck.stmts.items(.end)[s]) {
            if (deck.stmts.items(.kind)[s] != rows.Kind.of(.section)) continue;
            if (deck.row(.section, s).name.n != want) continue;
            if (found == null) found = s else try w.report(.duplicate_section, .{ .stmt = s, .file = file }, @backingInt(want));
        }
        return found;
    }

    /// Records `at` as the statement that defines `name` in `map`. A name
    /// defined already keeps its first statement: one `duplicate_name` row.
    fn define(w: *Walk, map: []u32, name: core.Name, at: At) Allocator.Error!void {
        const n = @backingInt(name);
        assert(n < map.len);
        assert(at.stmt != rows.none);
        if (map[n] != rows.none) return w.report(.duplicate_name, at, n);
        map[n] = at.stmt;
    }

    /// Folds `.option` statement `at` into `options`.
    fn option(w: *Walk, at: At) Allocator.Error!void {
        const row = w.deck.row(.option, at.stmt);
        const o = &w.options;
        assert(o.defaults.tol.reltol > 0);
        inline for (.{ "reltol", "trtol", "dv" }) |key| @field(o.defaults.tol, key) = try w.ranged(@field(row, key), at, positive) orelse @field(o.defaults.tol, key);
        inline for (.{ "abstol", "vntol", "chgtol", "gmin" }) |key| @field(o.defaults.tol, key) = try w.ranged(@field(row, key), at, .{}) orelse @field(o.defaults.tol, key);
        if (try w.ranged(row.itl1, at, iterations)) |v| o.defaults.tol.itl1 = @intFromFloat(v);
        if (try w.ranged(row.itl2, at, iterations)) |v| o.defaults.tol.itl2 = @intFromFloat(v);
        if (try w.ranged(row.itl4, at, iterations)) |v| o.defaults.tol.itl4 = @intFromFloat(v);
        if (try w.ranged(row.maxwarns, at, .{ .hi = std.math.maxInt(u32), .whole = true })) |v| o.max_warns = @intFromFloat(v);
        o.defaults.temp_c = try w.ranged(row.temp, at, celsius) orelse o.defaults.temp_c;
        o.tnom_c = try w.ranged(row.tnom, at, celsius) orelse o.tnom_c;
        o.em_recovery = try w.ranged(row.em_recovery, at, .{ .lo = -std.math.inf(f64) }) orelse o.em_recovery;
        o.scale = try w.ranged(row.scale, at, .{ .hi = std.math.floatMax(f64), .open = true }) orelse o.scale;
        if (try w.ranged(row.wnflag, at, .{ .lo = -std.math.inf(f64), .whole = true })) |v| o.wnflag = v != 0;
        w.maxord = try w.ranged(row.maxord, at, .{ .lo = 1, .whole = true }) orelse w.maxord;
        if (row.method) |m| o.defaults.method = switch (m) {
            .trap => .trapezoidal,
            .gear => .gear_2,
        };
        if (row.emirfile) |text| o.emir_file = try w.arena.dupe(u8, try lexer.unescape(w.arena, w.deck.text(at.file, text)));
        o.soa = o.soa or row.soa;
        assert(o.defaults.tol.reltol > 0);
    }

    /// The value option slot `slot` (an optional value slot) gives when
    /// it is a constant inside `r`. Null when the key is absent, and null
    /// with one row when it is given and is no such value: `constant`'s
    /// row, or `out_of_range`.
    fn ranged(w: *Walk, slot: anytype, at: At, r: Range) Allocator.Error!?f64 {
        assert(r.lo <= r.hi);
        const bits: u32 = (slot orelse return null).v;
        const raw = try w.constant(&w.f, bits, at) orelse return null;
        assert(!std.math.isNan(raw));
        const v = if (r.whole) @floor(0.5 + raw) else raw;
        const ok = v <= r.hi and (v > r.lo or (!r.open and v == r.lo));
        if (!ok) try w.report(.out_of_range, at, 0);
        return if (ok) v else null;
    }

    /// The number of the value slot bits `bits` over `scope`
    /// (`globals.Scope.number`); null, with the scope's refusal as one
    /// row at `at`, when it has none.
    fn constant(w: *Walk, scope: *globals.Scope, bits: u32, at: At) Allocator.Error!?f64 {
        assert(at.stmt < w.deck.stmts.len);
        if (try scope.number(bits)) |v| return v;
        try w.report(scope.refusal.code, at, scope.refusal.arg);
        assert(w.diags.items.len > 0);
        return null;
    }

    /// Appends one error row for `code` at statement `at`; nothing during
    /// the first walk, whose rows the second one reports.
    fn report(w: *Walk, code: core.diag.Code, at: At, arg: u32) Allocator.Error!void {
        assert(core.diag.info(code).severity == .err);
        assert(at.stmt < w.deck.stmts.len);
        if (w.scan) return;
        try w.diags.append(w.arena, .{ .code = code, .file = at.file, .at = w.deck.stmts.items(.at)[at.stmt], .arg = arg });
    }
};

/// Walks `deck` from its own file and returns what it declares. All
/// memory is `arena`'s, which must outlive the result: no slice of the
/// result points into `deck`. Fails only with `OutOfMemory`: a problem of
/// the deck is a row of `Declared.diags`, and the walk goes on past it.
/// Asserts that `deck` read with no error row (`core.diag.hasError`).
pub fn declare(arena: Allocator, deck: *const Deck) Allocator.Error!Declared {
    assert(deck.files.len >= 1);
    assert(!core.diag.hasError(deck.diags.items));
    const names = deck.names.offs.items.len -| 1;
    const func = try arena.alloc(u32, names);
    const func_u = try arena.alloc(u32, names);
    @memset(func, rows.none);
    @memset(func_u, rows.none);
    var w: Walk = .{ .arena = arena, .deck = deck, .master = try arena.alloc(u32, names), .func = func, .global = try arena.alloc(bool, names), .func_u = func_u, .u = try globals.Scope.init(arena, deck, func_u), .f = try globals.Scope.init(arena, deck, func) };
    @memset(w.master, rows.none);
    @memset(w.global, false);
    try w.stack.ensureTotalCapacityPrecise(arena, frames_max);
    // A deck that reads no file twice keeps at most its statements.
    try w.order.ensureTotalCapacity(arena, deck.stmts.len);
    try w.order_file.ensureTotalCapacity(arena, deck.stmts.len);
    try w.walk();
    w.scan = false;
    try w.walk();
    // One pass over the kept statements: each parameter settled where it
    // is defined, each option folded over the settled scope.
    for (w.order.items, w.order_file.items) |s, file| {
        const at: At = .{ .stmt = s, .file = file };
        const kind = deck.stmts.items(.kind)[s];
        if (kind == rows.Kind.of(.param) and !try w.f.settle(s)) try w.report(w.f.refusal.code, at, w.f.refusal.arg);
        if (kind == rows.Kind.of(.option)) try w.option(at);
    }
    // After every statement, as the old reader did: a `method` given
    // later does not undo it.
    if (w.maxord != null and w.maxord.? < 2) w.options.defaults.method = .backward_euler;
    assert(w.order.items.len == w.order_file.items.len);
    return .{ .order = w.order.items, .order_file = w.order_file.items, .master = w.master, .func = w.func, .global = w.global, .title = w.title, .options = w.options, .scope = w.f, .diags = w.diags.items };
}
