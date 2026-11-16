//! The ESPice reader's entry: a deck and every file it names, read once
//! each into one `Deck`. In: the deck's path, or its bytes and the path
//! they stand for. Out: the rows of every file, the links from each
//! `.include` and `.lib` statement to its file, and every problem as a
//! `core.Diag` row, sorted by file and offset. Reading never stops at a
//! problem: a deck with an error row is not elaborated, and that is the
//! caller's test (`core.diag.hasError`).
//! Cites: docs/using/language.md "Files" (a relative path is looked for
//! in the working directory, then beside the file that names it, then
//! beside the top deck).
//!
//! Contents:
//! - `pub const Deck`
//! - `pub const Source`
//! - `pub const files_max`
//! - `pub const pad`
//! - `pub fn parse(arena: Allocator, io: Io, source: Source) Allocator.Error!Deck`

const std = @import("std");
const core = @import("core");
const lexer = @import("lexer.zig");
const rows = @import("rows.zig");
const slots = @import("slots.zig");
const statements = @import("statements.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const FileId = core.diag.FileId;

/// What `parse` returns.
pub const Deck = rows.Deck;

/// The deck to read.
pub const Source = struct {
    /// The deck's path: files it names are looked for beside it.
    path: []const u8,
    /// The deck's text when the caller has it; null reads `path`.
    bytes: ?[]const u8 = null,
};

/// A deck reads at most this many files; `FileId` is a `u16` whose top
/// value is `none`. A file past it is `file_not_found` where it is named.
pub const files_max: u32 = std.math.maxInt(u16) - 1;

/// Zero bytes that follow every file's bytes in its buffer and are no
/// part of the file: a lexer that reads whole blocks may read them. A
/// file is read once, into the one buffer the lexer scans.
pub const pad = 64;

/// The files read so far by resolved path.
const Paths = std.StringHashMapUnmanaged(FileId);

/// Reads `source` and every file its statements name, each once. All
/// memory, the rows' and the files' bytes, is `arena`'s. Fails only with
/// `OutOfMemory`: a file that cannot be read is a `file_not_found` row
/// where it is named (for the deck itself: at its first byte, with no
/// statements).
pub fn parse(arena: Allocator, io: Io, source: Source) Allocator.Error!Deck {
    assert(source.path.len > 0);
    var deck: Deck = .{};
    var once: statements.Once = .empty;
    var paths: Paths = .empty;
    const bytes = if (source.bytes) |given| try padded(arena, given) else try readFile(arena, io, source.path);
    try deck.files.append(arena, .{ .path = source.path, .bytes = bytes orelse "", .first = 0, .end = 0 });
    try paths.put(arena, try std.fs.path.resolve(arena, &.{source.path}), .top);
    if (bytes == null) try deck.diags.append(arena, .{ .code = .file_not_found, .at = 0 });
    var f: u32 = 0;
    // Bound: one pass per file; `files` stops growing at `files_max`.
    while (f < deck.files.len) : (f += 1) {
        const id: FileId = @fromBackingInt(@as(u16, @intCast(f)));
        const first_include = deck.includes.len;
        var reader: slots.Reader = .{ .gpa = arena, .deck = &deck, .file = id, .src = deck.files.items(.bytes)[f] };
        deck.files.items(.first)[f] = @intCast(deck.stmts.len);
        try statements.read(&reader, &once, f == 0);
        deck.files.items(.end)[f] = @intCast(deck.stmts.len);
        for (first_include..deck.includes.len) |k| try link(arena, io, &deck, &paths, k);
    }
    try markIncludeSites(arena, &deck);
    std.sort.block(core.Diag, deck.diags.items, {}, diagBefore);
    assert(deck.files.len >= 1);
    return deck;
}

// ---- private ----

/// A copy of `bytes` followed by `pad` zero bytes; null when they do not
/// fit a `u32` offset.
fn padded(arena: Allocator, bytes: []const u8) Allocator.Error!?[]const u8 {
    if (bytes.len >= std.math.maxInt(u32)) return null;
    const buffer = try arena.alloc(u8, bytes.len + pad);
    @memcpy(buffer[0..bytes.len], bytes);
    @memset(buffer[bytes.len..], 0);
    assert(buffer.len == bytes.len + pad);
    return buffer[0..bytes.len];
}

/// The bytes of the file at `path`, read once into a buffer that holds
/// `pad` zero bytes after them; null when the file cannot be read, does
/// not fit a `u32` offset, or grew while it was read.
fn readFile(arena: Allocator, io: Io, path: []const u8) Allocator.Error!?[]const u8 {
    assert(path.len > 0);
    const dir = Io.Dir.cwd();
    // Every failure of the stat and of the read is "cannot be read".
    const stat = dir.statFile(io, path, .{}) catch return null;
    if (stat.size >= std.math.maxInt(u32)) return null;
    const size: usize = @intCast(stat.size);
    const buffer = try arena.alloc(u8, size + pad);
    const got = dir.readFile(io, path, buffer) catch return null;
    if (got.len > size) return null;
    @memset(buffer[got.len..], 0);
    assert(got.ptr == buffer.ptr);
    return got;
}

/// Finds or reads the file include row `k` names and sets the row's
/// `file`. The name is tried as written (the working directory, or an
/// absolute path), then beside the file that names it, then beside the
/// deck. No file: `file_not_found` at the name.
fn link(arena: Allocator, io: Io, deck: *Deck, paths: *Paths, k: usize) Allocator.Error!void {
    assert(k < deck.includes.len);
    const stmt = deck.includes.items(.stmt)[k];
    const from = deck.includes.items(.from)[k];
    assert(deck.includes.items(.file)[k] == .none);
    const kind = deck.stmts.items(.kind)[stmt];
    const string = if (kind == rows.Kind.of(.include)) deck.row(.include, stmt).file else deck.row(.lib, stmt).file;
    const name = try lexer.unescape(arena, deck.text(from, string));
    const dirs = [_][]const u8{
        ".",
        std.fs.path.dirname(deck.files.items(.path)[@backingInt(from)]) orelse ".",
        std.fs.path.dirname(deck.files.items(.path)[0]) orelse ".",
    };
    for (dirs) |dir| {
        const path = try std.fs.path.resolve(arena, &.{ dir, name });
        if (paths.get(path)) |id| {
            deck.includes.items(.file)[k] = id;
            return;
        }
        if (deck.files.len >= files_max) break;
        const bytes = try readFile(arena, io, path) orelse continue;
        const id: FileId = @fromBackingInt(@as(u16, @intCast(deck.files.len)));
        try deck.files.append(arena, .{ .path = path, .bytes = bytes, .first = 0, .end = 0 });
        try paths.put(arena, path, id);
        deck.includes.items(.file)[k] = id;
        return;
    }
    try deck.diags.append(arena, .{ .code = .file_not_found, .file = from, .at = string.at - 1, .len = @intCast(@min(string.len + 2, std.math.maxInt(u16))) });
}

/// Adds one `include_site` row at every statement that reads a file
/// with an error, and so on up to the deck: the path from the deck to
/// each error is in the rows.
fn markIncludeSites(arena: Allocator, deck: *Deck) Allocator.Error!void {
    assert(deck.files.len >= 1);
    const bad = try arena.alloc(bool, deck.files.len);
    @memset(bad, false);
    for (deck.diags.items) |d| {
        if (core.diag.info(d.code).severity == .err) bad[@backingInt(d.file)] = true;
    }
    const marked = try arena.alloc(bool, deck.includes.len);
    @memset(marked, false);
    const inc = deck.includes.slice();
    var changed = true;
    var passes: usize = 0;
    // Bound: every pass but the last marks at least one row.
    while (changed) : (passes += 1) {
        assert(passes <= inc.len);
        changed = false;
        for (inc.items(.stmt), inc.items(.from), inc.items(.file), marked) |stmt, from, file, *done| {
            if (done.* or file == .none or !bad[@backingInt(file)]) continue;
            done.* = true;
            changed = true;
            bad[@backingInt(from)] = true;
            try deck.diags.append(arena, .{ .code = .include_site, .file = from, .at = deck.stmts.items(.at)[stmt] });
        }
    }
}

fn diagBefore(_: void, a: core.Diag, b: core.Diag) bool {
    assert(a.file != .none);
    assert(b.file != .none);
    if (a.file != b.file) return @backingInt(a.file) < @backingInt(b.file);
    return a.at < b.at;
}
