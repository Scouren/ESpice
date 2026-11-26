//! The rows a deck is read into, and the one form every typed row takes
//! in them. In: nothing. Out: `Deck`, the tables the reader appends to and
//! the elaborator reads; and a word form (`width`, `put`, `get`) that
//! stores any schema struct as `u32` words, so one table (`Deck.words`)
//! holds every directive's row, every list's elements and every range.
//! A row holds ids and numbers only; it is plain data that two reads of
//! the same bytes reproduce word for word.
//! Cites: docs/using/language.md "Files and statements"; data-oriented
//! design (one table per fact, u32 handles, no pointer in a row).
//!
//! Contents:
//! - `pub const none: u32`
//! - `pub const Kind = enum(u8)`: `of`, `directive`
//! - `pub const Stmt`, `pub const Instance`, `pub const File`, `pub const Include`
//! - `pub const Range`
//! - `pub fn Item(comptime L: type) type`
//! - `pub const Deck`: `row`, `settings`, `item`, `range`, `text`, `number`
//! - `pub fn width(comptime T: type) u32`
//! - `pub fn put(comptime T: type, v: T, out: []u32) void`
//! - `pub fn get(comptime T: type, in: []const u32) T`

const std = @import("std");
const core = @import("core");
const lexer = @import("lexer.zig");
const expr = @import("expr.zig");
const schema = @import("schema.zig");
const calls = @import("schema_calls.zig");
const devices = @import("schema_devices.zig");
const assert = std.debug.assert;

/// An absent row: a block with no owner, a statement not yet closed.
pub const none: u32 = std.math.maxInt(u32);

/// What a statement is: a directive (the value is `schema.Directive`'s)
/// or an instance.
pub const Kind = enum(u8) {
    instance = 255,
    _,

    /// The kind of directive `d`.
    pub fn of(d: schema.Directive) Kind {
        const k: Kind = @fromBackingInt(@backingInt(d));
        assert(k != .instance);
        assert(@backingInt(k) < @typeInfo(schema.Directive).@"enum".field_names.len);
        return k;
    }

    /// The directive of a kind, null for an instance.
    pub fn directive(k: Kind) ?schema.Directive {
        if (k == .instance) return null;
        assert(@backingInt(k) < @typeInfo(schema.Directive).@"enum".field_names.len);
        return @fromBackingInt(@backingInt(k));
    }
};

/// One statement, in file order. 13 bytes as columns.
pub const Stmt = struct {
    kind: Kind,
    /// Byte offset of its first token in its file.
    at: u32,
    /// A directive: the first word of its row in `Deck.words`. An
    /// instance: its row in `Deck.instances`.
    row: u32,
    /// One past the last statement of its block; itself + 1 for a
    /// statement that owns none.
    end: u32,
};

/// One instance statement: `name (nodes) master setting...`. 19 bytes as
/// columns. Range: a statement has under 65,536 nodes.
pub const Instance = struct {
    name: core.Name,
    /// `core.no_name` for a primitive, whose name is its `prim`'s.
    master: core.Name,
    /// Its nodes are `Deck.nodes[nodes..][0..n_nodes]`, in written order.
    nodes: u32,
    /// The first word of its settings in `Deck.words`: a
    /// `devices.SpecOf(prim)`.
    row: u32,
    n_nodes: u16,
    prim: devices.Primitive,
};

/// One file read, once however many statements name it. Row 0 is the
/// deck's own file. A cold table of a few rows: it alone holds slices.
pub const File = struct {
    /// The path it was read from, as resolved.
    path: []const u8,
    bytes: []const u8,
    /// Its statements are rows `first..end` of `Deck.stmts`.
    first: u32,
    end: u32,
};

/// One `.include` or `.lib` statement and the file it reads; `file` is
/// `none` when the file could not be read.
pub const Include = struct {
    stmt: u32,
    /// The file the statement stands in.
    from: core.diag.FileId,
    file: core.diag.FileId,
};

/// A range as stored: the call (`lin`, `dec`, `oct`) or the list.
pub const Range = union(enum) {
    call: calls.RangeCall,
    list: schema.List(schema.Expr, 1, schema.unbounded),
};

comptime {
    assert(@sizeOf(Kind) == 1);
    assert(@sizeOf(devices.Primitive) == 1);
    assert(@sizeOf(Include) == 8);
    // An expression handle is stored as its bits in a value slot.
    assert(@sizeOf(expr.Val) == @sizeOf(u32));
}

/// Everything read from a deck and the files it names. Every table is
/// only appended to while reading and is immutable after; all memory is
/// the arena's that `parse` was given.
pub const Deck = struct {
    /// Every name, lower-cased: nodes, instances, masters, parameters, keys.
    names: core.InternPool = .{},
    /// Every expression's ops and constants.
    tape: core.expr.Tape = .{},
    /// Literals that stand alone as a value, with the unit they carried.
    nums: std.MultiArrayList(expr.Num) = .empty,
    /// Expressions: spans of `tape`.
    exprs: std.ArrayList(core.expr.Span) = .empty,
    files: std.MultiArrayList(File) = .empty,
    stmts: std.MultiArrayList(Stmt) = .empty,
    /// Typed rows in word form: directive rows, instance settings, list
    /// elements, open settings, ranges.
    words: std.ArrayList(u32) = .empty,
    instances: std.MultiArrayList(Instance) = .empty,
    nodes: std.ArrayList(core.Name) = .empty,
    includes: std.MultiArrayList(Include) = .empty,
    /// Every problem, sorted by file, then offset.
    diags: std.ArrayList(core.Diag) = .empty,

    /// The row of statement `stmt`, which is a `d`. Asserts the kind.
    pub fn row(deck: *const Deck, comptime d: schema.Directive, stmt: u32) schema.SpecOf(d) {
        assert(stmt < deck.stmts.len);
        assert(deck.stmts.items(.kind)[stmt] == Kind.of(d));
        const S = schema.SpecOf(d);
        return get(S, deck.words.items[deck.stmts.items(.row)[stmt]..][0..comptime width(S)]);
    }

    /// The settings of instance `inst`, whose `prim` is `p`. Asserts it.
    pub fn settings(deck: *const Deck, comptime p: devices.Primitive, inst: u32) devices.SpecOf(p) {
        assert(inst < deck.instances.len);
        assert(deck.instances.items(.prim)[inst] == p);
        const S = devices.SpecOf(p);
        return get(S, deck.words.items[deck.instances.items(.row)[inst]..][0..comptime width(S)]);
    }

    /// Element `i` of sequence `seq` (a `List`, `Tuple`, `Group`, `Many`
    /// or `Open` value of type `L`). Asserts `i < seq.len`.
    pub fn item(deck: *const Deck, comptime L: type, seq: L, i: u32) Item(L) {
        const w = comptime width(Item(L));
        assert(i < seq.len);
        assert(seq.start + seq.len * w <= deck.words.items.len);
        return get(Item(L), deck.words.items[seq.start + i * w ..][0..w]);
    }

    /// The range a `schema.Range` slot's `id` names.
    pub fn range(deck: *const Deck, id: u32) Range {
        const w = comptime width(Range);
        assert(id <= deck.words.items.len);
        assert(w <= deck.words.items.len - id);
        return get(Range, deck.words.items[id..][0..w]);
    }

    /// The bytes of string `s` of file `file`, between its quotes and as
    /// written (`lexer.unescape` reads the escapes).
    pub fn text(deck: *const Deck, file: core.diag.FileId, s: schema.String) []const u8 {
        const bytes = deck.files.items(.bytes)[@backingInt(file)];
        assert(s.at <= bytes.len);
        assert(s.len <= bytes.len - s.at);
        return bytes[s.at..][0..s.len];
    }

    /// The literal a value slot's bits `v` hold, or null when the value
    /// is a name or an expression.
    pub fn number(deck: *const Deck, v: u32) ?expr.Num {
        const val: expr.Val = @bitCast(v);
        if (val.tag != .num) return null;
        assert(val.ix < deck.nums.len);
        return deck.nums.get(val.ix);
    }
};

/// The element row of a sequence type: `L.Elem` for a `List`, `Tuple`,
/// `Group` or `Many`; the key and the value for an `Open`.
pub fn Item(comptime L: type) type {
    if (@hasDecl(L, "Elem")) return L.Elem;
    return struct { key: L.Key, val: L.Val };
}

/// The number of `u32` words a `T` takes: 1 for a flag, an enum, an id;
/// 1 + its payload for an optional; the sum of its fields for a struct;
/// 1 + its widest member for a union. Any other type does not compile.
pub fn width(comptime T: type) u32 {
    const w = comptime widthOf(T);
    assert(w <= std.math.maxInt(u16));
    return w;
}

/// Writes `v` as words into `out`. An absent optional and the unused
/// words of a union member are 0, so equal values give equal words.
/// Asserts `out.len == width(T)`.
pub fn put(comptime T: type, v: T, out: []u32) void {
    assert(out.len == comptime width(T));
    switch (@typeInfo(T)) {
        .bool => out[0] = @intFromBool(v),
        .@"enum" => out[0] = @backingInt(v),
        .int => out[0] = v,
        .optional => |o| if (v) |x| {
            out[0] = 1;
            put(o.child, x, out[1..]);
        } else @memset(out, 0),
        .@"struct" => |s| {
            comptime var at: u32 = 0;
            inline for (s.field_names, s.field_types) |name, F| {
                const w = comptime width(F);
                put(F, @field(v, name), out[at..][0..w]);
                at += w;
            }
        },
        .@"union" => {
            @memset(out, 0);
            switch (v) {
                inline else => |x, tag| {
                    out[0] = @backingInt(tag);
                    put(@TypeOf(x), x, out[1..][0..comptime width(@TypeOf(x))]);
                },
            }
        },
        else => comptime unreachable, // else: `width` refused the type
    }
}

/// Reads the `T` that `put` wrote into `in`. Asserts `in.len == width(T)`.
pub fn get(comptime T: type, in: []const u32) T {
    assert(in.len == comptime width(T));
    switch (@typeInfo(T)) {
        .bool => return in[0] != 0,
        .@"enum" => |e| return @fromBackingInt(@as(e.tag_type, @intCast(in[0]))),
        .int => return @intCast(in[0]),
        .optional => |o| return if (in[0] == 0) null else get(o.child, in[1..]),
        .@"struct" => |s| {
            var v: T = undefined;
            comptime var at: u32 = 0;
            inline for (s.field_names, s.field_types) |name, F| {
                const w = comptime width(F);
                @field(v, name) = get(F, in[at..][0..w]);
                at += w;
            }
            return v;
        },
        .@"union" => {
            const Tag = std.meta.Tag(T);
            const tag: Tag = @fromBackingInt(@as(@typeInfo(Tag).@"enum".tag_type, @intCast(in[0])));
            switch (tag) {
                inline else => |t| {
                    const F = @FieldType(T, @tagName(t));
                    return @unionInit(T, @tagName(t), get(F, in[1..][0..comptime width(F)]));
                },
            }
        },
        else => comptime unreachable, // else: `width` refused the type
    }
}

// ---- private ----

fn widthOf(comptime T: type) u32 {
    @setEvalBranchQuota(100_000);
    return switch (@typeInfo(T)) {
        .bool, .@"enum" => 1,
        .int => |i| if (i.bits <= 32) 1 else @compileError("no word form for " ++ @typeName(T)),
        .optional => |o| 1 + widthOf(o.child),
        .@"struct" => |s| blk: {
            var n: u32 = 0;
            for (s.field_types) |F| n += widthOf(F);
            break :blk n;
        },
        .@"union" => |u| blk: {
            var n: u32 = 0;
            for (u.field_types) |F| n = @max(n, widthOf(F));
            break :blk 1 + n;
        },
        else => @compileError("no word form for " ++ @typeName(T)),
    };
}
